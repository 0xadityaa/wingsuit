import { useState, useRef, useEffect } from 'react'
import {
  call,
  on,
  preview,
  query,
  type DaemonStatus,
  type LaunchMode,
  type RunStatus,
  type Tab,
} from './tauri'
import { simulate } from './mockBridge'

export type Step = { line: string; verdict: string; ms: number; reason?: string }
export type Task = { task: string; mode: LaunchMode; steps?: string[]; replay?: boolean }
type Run = Task & {
  external?: boolean
  id: string
  started: number
  ms: number
  tokens?: number
  cost?: number
  tiles: Step[]
  phase: string
  message?: string
  gate?: { id: string; line: string; reason: string; deadline: number }
}
const blank = (id: string, task: Task): Run => ({
  ...task,
  id,
  started: Date.now(),
  ms: 0,
  tiles: [],
  phase: 'Acting',
})
function samples(): Run[] {
  return [
    'Schedule a design review',
    'Organize the Downloads folder',
    'Draft a follow-up email',
    'Add a new contact',
    'Open the project brief',
  ].map((task, i) => {
    const count = [12, 15, 9, 13, 7][i],
      replay = i === 1 || i === 3
    return {
      ...blank('sample' + i, { task, mode: i === 2 ? 'dry-run' : 'act' }),
      phase: i === 2 ? 'Dry-Run' : 'Verified',
      started: Date.now() - [2, 14, 32, 58, 120][i] * 60000,
      tokens: replay ? 0 : [1248, 0, 864, 0, 482][i],
      replay,
      ms: [2840, 960, 1760, 1250, 820][i],
      tiles: Array.from({ length: count }, (_, n) => ({
        line: ['click 3', 'key tab', 'fill 5 "[redacted]"', 'scroll down', 'click 9'][n % 5],
        ms: 60 + n * 11,
        verdict: i === 2 ? 'dry-run' : n === 4 && i === 0 ? 'retry' : 'verified',
      })),
    }
  })
}
const offline: DaemonStatus = {
  connected: false,
  running: false,
  stopped: false,
  url: '',
  pid: null,
  active_run_id: '',
  mode: '',
  version: '',
}
export function useSession() {
  const [checking, check] = useState(true)
  const [daemon, setDaemon] = useState(offline)
  const [tab, setTab] = useState<Tab>('overview')
  const [hud, setHud] = useState(new URLSearchParams(location.search).get('view') === 'hud')
  const [history, setHistory] = useState<Run[]>(() => (preview ? samples() : []))
  const [run, setRun] = useState<Run>()
  const current = useRef<Run | undefined>(undefined)
  const pending = useRef<Task | undefined>(undefined)
  const [error, setError] = useState('')
  const [busy, setBusy] = useState(false)
  const [version, setVersion] = useState('')
  const [target, setTarget] = useState('')
  const connectedTarget = daemon.mode.startsWith('app:') ? daemon.mode.slice(4) : ''
  const [humanStopped, setHumanStopped] = useState(false)
  const reconnecting = !daemon.connected && daemon.pid !== null
  const connection = checking
    ? 'Connecting'
    : reconnecting
      ? 'Reconnecting'
      : !daemon.connected
        ? 'Offline'
        : humanStopped
          ? 'Stopped'
          : 'Ready'
  const needsRestart =
    daemon.connected && (humanStopped || (!preview && target !== connectedTarget))
  const fail = (e: unknown) => setError(e instanceof Error ? e.message : String(e))
  function update(r?: Run) {
    current.current = r
    setRun(r)
  }
  function begin(id: string) {
    if (current.current?.id === id) return
    update({
      ...blank(id, pending.current ?? { task: 'Daemon run · ' + id, mode: 'act' }),
      external: !pending.current,
    })
  }
  function finish(s: RunStatus) {
    const r = current.current
    if (!r || r.id !== s.run_id || s.state === 'running') return
    const phase =
      s.human_stopped || s.stopped || s.state === 'stopped'
        ? 'Stopped'
        : s.state !== 'finished' || /^failed/.test(s.outcome)
          ? 'Failed'
          : s.outcome.startsWith('needs an answer')
            ? 'Paused'
            : r.mode === 'dry-run'
              ? 'Dry-Run'
              : r.mode === 'point'
                ? 'Pointed'
                : r.mode === 'chat'
                  ? 'Replied'
                  : 'Verified'
    const done = {
      ...r,
      phase,
      gate: undefined,
      ms: s.wall_ms,
      tiles: r.tiles.map((t) =>
        t.verdict === 'pending' && /^done\b/.test(t.line) && phase === 'Verified'
          ? { ...t, verdict: 'verified' }
          : t,
      ),
      message: phase === 'Failed' || phase === 'Stopped' ? s.outcome : r.message || s.outcome,
    }
    if (s.human_stopped) setHumanStopped(true)
    update(done)
    setHistory((old) => [done, ...old.filter((x) => x.id !== s.run_id)].slice(0, 30))
  }
  function receive(d: Record<string, unknown>) {
    if (d.type === 'run.started') return begin(String(d.run_id))
    if (d.type === 'run.finished') return finish(d.run as RunStatus)
    if (d.run && typeof d.run === 'string' && !current.current) begin(d.run)
    const prev = current.current
    if (!prev || (typeof d.run === 'string' && d.run !== prev.id)) return
    const ms = Number(d.t_ms ?? prev.ms)
    const r = { ...prev, ms, tiles: [...prev.tiles] }
    const line = String(d.line ?? ''),
      reason = String(d.reason ?? ''),
      text = String(d.text ?? '')
    const add = (verdict: string, action = line) =>
      r.tiles.push({ line: action, verdict, ms: Math.max(0, ms - prev.ms), reason })
    const last = r.tiles.at(-1)
    switch (d.type) {
      case 'approval.needed':
        r.gate = { id: String(d.approval_id), line, reason, deadline: Date.now() + 60000 }
        r.phase = 'Awaiting Approval'
        break
      case 'recipe_matched':
        r.replay = true
        break
      case 'usage':
        r.tokens = (r.tokens ?? 0) + Number(d.input) + Number(d.output)
        r.cost = (r.cost ?? 0) + Number(d.cost_usd)
        r.replay = false
        break
      case 'stall_detected':
      case 'premature_stop':
        r.phase = 'Retrying'
        add('retry', 'done refused')
        break
      case 'action_line':
        r.phase = 'Acting'
        r.gate = undefined
        add('pending')
        break
      case 'result':
        if (last?.verdict === 'pending') {
          const failed = /^(not run|failed)/i.test(text)
          r.tiles[r.tiles.length - 1] = {
            ...last,
            verdict: failed ? 'failed' : 'verified',
            ms: ms - prev.ms,
            reason: text,
          }
          if (failed) r.phase = 'Retrying'
        }
        break
      case 'dry_run':
        r.mode = 'dry-run'
        add(String(d.verdict))
        break
      case 'pointed':
        r.message = String(d.label) + ' · @' + d.x + ',' + d.y
        add('pointed', r.message)
        break
      case 'said':
        r.message = text
        break
      case 'blocked':
        add('block')
        r.message = reason
        break
      case 'note':
        if (/did not change|premature|no change|no visible change/i.test(text)) r.phase = 'Retrying'
        if (/handing over to model/.test(text)) r.replay = false
        break
    }
    update(r)
  }
  useEffect(() => {
    let alive = true,
      lastSeq = -1
    const clean: Array<() => void> = []
    function watch(p: Promise<() => void>) {
      p.then((fn) => (alive ? clean.push(fn) : fn())).catch(fail)
    }
    function status(d: DaemonStatus) {
      check(false)
      setDaemon(d)
      if (!d.connected) {
        lastSeq = -1
        setHumanStopped(false)
        update()
      } else if (!preview) setTarget(d.mode.startsWith('app:') ? d.mode.slice(4) : '')
      if (d.active_run_id) begin(d.active_run_id)
    }
    watch(
      on('daemon-event', ({ seq, data }) => {
        if (seq <= lastSeq && data.type !== 'run.started') return
        lastSeq = seq
        receive(data)
      }),
    )
    watch(on('daemon-status', status))
    watch(on('navigate', (e) => setTab(e.tab)))
    watch(on('shortcut-toggle', () => document.querySelector<HTMLInputElement>('#task')?.focus()))
    call('daemon_status')
      .then(status)
      .catch(fail)
      .finally(() => check(false))
    call('app_info')
      .then((info) => setVersion(info.version))
      .catch(fail)
    return () => {
      alive = false
      clean.forEach((fn) => fn())
    }
  }, [])
  const active = !!run && ['Acting', 'Retrying', 'Awaiting Approval'].includes(run.phase)
  useEffect(() => {
    if (!active || !run || preview) return
    const id = setInterval(
      () =>
        call('run_get', { runId: run.id })
          .then((s) => {
            if (current.current?.id === run.id && s.state !== 'running') finish(s)
          })
          .catch(fail),
      1800,
    )
    return () => clearInterval(id)
  }, [active, run?.id])
  async function power(action: 'start' | 'stop' | 'restart') {
    setBusy(true)
    setError('')
    try {
      if (action !== 'start') {
        await call('daemon_stop')
        setHumanStopped(false)
        setDaemon(offline)
      }
      if (action !== 'stop') {
        setDaemon(await call('daemon_start', { app: target || null }))
      }
    } catch (e) {
      fail(e)
    } finally {
      setBusy(false)
    }
  }
  async function launch(request: Task) {
    if (!request.task.trim() || busy || active) return
    setBusy(true)
    setError('')
    pending.current = request
    try {
      const { task, mode, steps, replay } = request
      if (!preview && mode === 'point') {
        pending.current = undefined
        if (task.startsWith('-')) throw Error('Enter a control name, number or @x,y.')
        const started = Date.now()
        const message = await query('point', task, ...(target ? ['--app', target] : []))
        const ms = Date.now() - started
        if (
          current.current &&
          ['Acting', 'Retrying', 'Awaiting Approval'].includes(current.current.phase)
        )
          return
        const point = {
          ...blank('point-' + started, request),
          ms,
          message,
          phase: 'Pointed',
          tiles: [{ line: task, ms, verdict: 'pointed' }],
        }
        update(point)
        setHistory((old) => [point, ...old].slice(0, 30))
        return
      }
      if (!preview && mode === 'chat') throw Error('Use wingsuit chat in Terminal for this mode.')
      if (humanStopped) throw Error('Restart the daemon after Esc-Esc to run again.')
      if (needsRestart) throw Error('Restart the daemon to change the target app.')
      const result =
        preview && (steps || mode === 'point' || mode === 'chat' || replay)
          ? simulate(task, mode, replay, steps)
          : await call('run_start', {
              task,
              mode: mode === 'point' || mode === 'chat' ? 'guide' : mode,
              guide: mode === 'guide',
              dryRun: mode === 'dry-run',
            })
      begin(result.run_id)
      setTab('overview')
    } catch (e) {
      if (/\b409\b|human_stopped/.test(String(e)) && request.mode !== 'point') {
        const status = await call('daemon_status').catch(() => undefined)
        if (status?.running) {
          fail('Another run is active. Wait for it to finish and try again.')
          if (status.active_run_id) {
            pending.current = undefined
            begin(status.active_run_id)
          }
        } else if (status?.stopped || /human_stopped/.test(String(e))) {
          setHumanStopped(true)
        } else {
          fail('Run unavailable (409). Retry, or restart the daemon after Esc-Esc.')
        }
      } else fail(e)
    } finally {
      pending.current = undefined
      setBusy(false)
    }
  }
  async function reply(allow: boolean) {
    if (!run?.gate || (allow && Date.now() >= run.gate.deadline)) return
    try {
      if (!(await call('approval_reply', { approvalId: run.gate.id, allow })).ok)
        throw Error('Approval expired. Run the task again to review it.')
      if (current.current?.gate?.id === run.gate.id)
        update({ ...run, phase: 'Acting', gate: undefined })
    } catch (e) {
      fail(e)
    }
  }
  async function stop() {
    if (!active || !run) return
    try {
      if (!(await call('run_stop', { runId: run.id })).ok)
        throw Error('Couldn’t stop the run. Press Escape twice to try again.')
    } catch (e) {
      fail(e)
    }
  }
  function switchView() {
    if (preview) setHud(!hud)
    else if (hud) call('open_control_center').catch(fail)
    else call('toggle_hud').catch(fail)
  }
  return {
    daemon,
    connection,
    checking,
    reconnecting,
    tab,
    setTab,
    hud,
    switchView,
    needsRestart,
    humanStopped,
    history,
    run,
    active,
    error,
    fail,
    busy,
    version,
    target,
    setTarget,
    power,
    launch,
    reply,
    stop,
    dismiss: () => update(),
  }
}
export type Session = ReturnType<typeof useSession>
