import type { Commands, DaemonStatus, Events, LaunchMode, RunStatus } from './tauri'

const bus = new EventTarget()
function emit<K extends keyof Events>(name: K, detail: Events[K]) {
  bus.dispatchEvent(new CustomEvent(name, { detail }))
}
export async function mockListen<K extends keyof Events>(name: K, fn: (data: Events[K]) => void) {
  const listener = (e: Event) => fn((e as CustomEvent).detail)
  bus.addEventListener(name, listener)
  return () => bus.removeEventListener(name, listener)
}

const daemon: DaemonStatus = {
  connected: true,
  running: false,
  stopped: false,
  version: '2.0',
  url: '127.0.0.1',
  mode: 'desktop',
  pid: null,
  active_run_id: '',
}
let seq = 0,
  start = 0,
  timer = 0,
  approvalId = ''
let run: RunStatus
let resume: () => void
const checks = new Set([
  'accessibility',
  'screen_recording',
  'input_monitoring',
  'server.ollama',
  'cli.claude',
  'cli.codex',
])
const status = () => emit('daemon-status', { ...daemon })
function event(type: string, data: Record<string, unknown> = {}) {
  run.wall_ms = Date.now() - start
  emit('daemon-event', { seq: ++seq, data: { type, run: run.run_id, t_ms: run.wall_ms, ...data } })
}
function finish(state = 'finished', outcome = 'done: Preview complete') {
  clearTimeout(timer)
  approvalId = ''
  run = { ...run, state, outcome, stopped: state === 'stopped', wall_ms: Date.now() - start }
  daemon.active_run_id = ''
  daemon.running = false
  event('run.finished', { run: { ...run } })
  status()
}
export function simulate(task: string, mode: LaunchMode, replay = false, steps?: string[]) {
  if (!daemon.connected || daemon.active_run_id) throw Error('Daemon unavailable or busy')
  start = Date.now()
  run = {
    run_id: 'demo-' + start,
    state: 'running',
    wall_ms: 0,
    turns: 1,
    actions: 0,
    stopped: false,
    human_stopped: false,
    outcome: '',
  }
  daemon.active_run_id = run.run_id
  daemon.running = true
  status()
  event('run.started', { run_id: run.run_id })
  if (replay) event('recipe_matched')
  else event('usage', { input: 890, output: 126, cost_usd: 0.002 })
  const risky = /send|publish|pay|delete|email|share|approve|confirm/i.test(task)
  const lines =
    steps ??
    (risky
      ? ['click 4', 'fill 7 "[redacted]"', 'click 12']
      : ['click 3', 'fill 5 "[redacted]"', 'click 8'])
  const gateLine = lines.at(-1)
  const reason = 'This action may send or change data outside the app.'
  const queue: Array<() => void> = []
  if (mode === 'point' || mode === 'guide') {
    queue.push(() =>
      event('pointed', {
        x: 384,
        y: 216,
        label: mode === 'point' ? task : 'Select the highlighted control',
      }),
    )
  } else if (mode === 'chat') {
    queue.push(() =>
      event('said', {
        text: 'Simulated reply · Use Guide to walk through the task without sending input.',
      }),
    )
  } else {
    lines.forEach((line, i) => {
      const gated = (risky || mode === 'dry-run') && line === gateLine
      if (mode === 'dry-run') {
        queue.push(() =>
          event('dry_run', {
            line,
            verdict: gated ? 'confirm' : 'allow',
            reason: gated ? reason : 'No sensitive input detected.',
          }),
        )
        return
      }
      if (gated)
        queue.push(() => {
          approvalId = 'demo-' + seq
          event('approval.needed', { approval_id: approvalId, line, reason })
        })
      queue.push(
        () => {
          run.actions++
          event('action_line', { line })
        },
        () => event('result', { text: 'ok' }),
      )
      if (i === 0 && !replay)
        queue.push(
          () => event('stall_detected'),
          () => event('action_line', { line }),
          () => event('result', { text: 'ok' }),
        )
    })
    if (mode === 'dry-run' && !steps)
      queue.push(() =>
        event('dry_run', {
          line: 'fill 15 "[redacted]"',
          verdict: 'block',
          reason: 'Protected password field.',
        }),
      )
  }
  resume = () => {
    if (!queue.length) return finish()
    queue.shift()!()
    timer = approvalId
      ? window.setTimeout(() => finish('stopped', 'Approval expired'), 60000)
      : window.setTimeout(resume, 370)
  }
  timer = window.setTimeout(resume, 360)
  return { run_id: run.run_id, status: 'running' }
}
export async function mockInvoke<K extends keyof Commands>(cmd: K, args: Commands[K][0]) {
  switch (cmd) {
    case 'daemon_start':
    case 'daemon_stop':
      if (daemon.active_run_id) finish('stopped', 'Daemon stopped')
      daemon.connected = cmd === 'daemon_start'
      status()
      return { ...daemon }
    case 'daemon_status':
      return { ...daemon }
    case 'app_info':
      return { version: '2.0', os: 'macOS', arch: 'preview', binary_exists: false, wingsuit_bin: null }
    case 'run_start': {
      const { task, mode } = args as Commands['run_start'][0]
      return simulate(task, mode)
    }
    case 'run_get':
      return { ...run }
    case 'run_stop':
      if (daemon.active_run_id === (args as { runId: string }).runId) finish('stopped', 'Stopped by you')
      return { ok: true, stopped: true }
    case 'approval_reply': {
      const reply = args as Commands['approval_reply'][0]
      if (!approvalId || approvalId !== reply.approvalId) return { ok: false }
      clearTimeout(timer)
      approvalId = ''
      if (reply.allow) resume()
      else finish('stopped', 'Approval denied')
      return { ok: true }
    }
    case 'open_macos_settings': {
      const key = (args as Commands['open_macos_settings'][0]).pane.replaceAll('-', '_')
      if (checks.has(key)) checks.delete(key)
      else checks.add(key)
      return
    }
    case 'cli_query': {
      const { subcommand } = args as Commands['cli_query'][0]
      if (subcommand === 'doctor')
        return {
          ok: true,
          stdout: JSON.stringify({
            checks: [...checks].map((name) => ({
              name,
              status: 'ok',
              text: name === 'server.ollama' ? 'qwen3:8b' : 'Available',
            })),
          }),
          stderr: '',
          code: 0,
        }
      throw Error('Command unavailable in preview')
    }
  }
}
