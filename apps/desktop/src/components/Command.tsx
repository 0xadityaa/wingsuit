import { useEffect, useRef, useState } from 'react'
import {
  ArrowUp,
  Check,
  ChevronDown,
  ChevronUp,
  Maximize2,
  Monitor,
  RotateCcw,
  ShieldQuestion,
  Square,
  X,
} from 'lucide-react'
import { call, preview, type LaunchMode } from '../lib/tauri'
import type { Session } from '../lib/session'
import { Segments } from './Segments'
import { BrandMark } from './BrandMark'
import { MicroTileGrid, tone } from './MicroTileGrid'
import { VerificationPill } from './VerificationPill'

const modes = { act: 'Act', guide: 'Guide', 'dry-run': 'Dry-Run', point: 'Point', chat: 'Chat' }
export function Command({ s }: { s: Session }) {
  const [task, setTask] = useState(s.run && !s.run.external ? s.run.task : '')
  const [mode, setMode] = useState<LaunchMode>(s.run?.mode ?? 'act')
  useEffect(() => {
    if (s.run && !s.run.external) {
      setMode(s.run.mode)
      setTask(s.run.task)
      validate(false)
    }
  }, [s.run?.id])
  const { active, daemon, hud, run } = s
  const [invalid, validate] = useState(false)
  const submit = () => {
    if (active || s.busy) return
    if (!task.trim()) {
      validate(true)
      document.getElementById('task')?.focus()
      return
    }
    if (!daemon.connected || s.needsRestart) {
      document.getElementById('power-action')?.focus()
      return
    }
    void s.launch({ task: task.trim(), mode })
  }
  return (
    <div className={'composer ' + (hud ? '' : 'panel')}>
      <div className="row prompt">
        <BrandMark size={31} />
        <input
          id="task"
          autoFocus={hud}
          name="task"
          aria-label="Task"
          aria-keyshortcuts="Meta+Enter Control+Enter"
          aria-invalid={invalid}
          aria-describedby={invalid ? 'task-error' : undefined}
          placeholder={
            mode === 'point'
              ? 'Find the Save button'
              : mode === 'chat'
                ? 'Ask a question…'
                : 'Describe a task…'
          }
          value={task}
          onChange={(e) => {
            validate(false)
            setTask(e.target.value)
          }}
          onKeyDown={(e) => {
            if (e.key === 'Enter' && !e.nativeEvent.isComposing) {
              e.preventDefault()
              submit()
            }
          }}
        />
        {hud && (
          <button className="icon" title="Open Control Center" onClick={s.switchView}>
            <Maximize2 />
          </button>
        )}
      </div>
      {invalid && (
        <p className="red" role="alert" id="task-error">
          Enter a task, such as “Open Calendar”.
        </p>
      )}
      <div className="row tools">
        <Segments
          label="Run mode"
          value={mode}
          onChange={setMode}
          options={(Object.keys(modes) as LaunchMode[]).map((value) => ({
            value,
            label: modes[value],
            disabled: !preview && value === 'chat',
            title: !preview && value === 'chat' ? 'Use wingsuit chat in Terminal' : undefined,
          }))}
        />
        <label className="target row">
          <Monitor />
          <select
            aria-label="Target app or window"
            disabled={active || s.busy}
            value={s.target}
            onChange={(e) => s.setTarget(e.target.value)}
          >
            <option value="">{preview ? 'Active window' : 'Daemon target'}</option>
            {['Safari', 'Mail', 'Notes', 'Finder', 'Contacts', 'Calendar', 'Google Chrome'].map(
              (name) => (
                <option key={name}>{name}</option>
              ),
            )}
          </select>
          <ChevronDown />
        </label>
        <div className="grow" />
        {!hud && !run && <VerificationPill phase={s.connection} />}
        {(s.needsRestart || s.reconnecting) && !active ? (
          <button
            id="power-action"
            className="primary"
            disabled={s.busy || s.checking}
            onClick={() => s.power('restart')}
          >
            {s.humanStopped ? 'Restart to resume' : s.reconnecting ? 'Restart' : 'Restart to apply'}
          </button>
        ) : !daemon.connected ? (
          <button
            id="power-action"
            className="primary"
            disabled={s.busy || s.checking}
            onClick={() => s.power('start')}
          >
            {s.checking ? 'Checking…' : s.busy ? 'Starting…' : 'Start daemon'}
          </button>
        ) : active ? (
          <button className="danger" title="Stop run" onClick={s.stop}>
            <Square size={11} fill="currentColor" />
            Stop <kbd>Esc×2</kbd>
          </button>
        ) : (
          <button className="primary" disabled={s.busy} id="run-task" title="Run" onClick={submit}>
            <ArrowUp />
            {s.busy ? 'Starting…' : 'Run'} <kbd>⌘↩</kbd>
          </button>
        )}
      </div>

      {s.humanStopped && (
        <p role="status">You stopped Wingsuit. Restart the daemon to run another task.</p>
      )}
    </div>
  )
}
export function Telemetry({ run: r }: { run: NonNullable<Session['run']> }) {
  return (
    <div className="row telemetry">
      <MicroTileGrid steps={r.tiles} />
      <code>{r.ms.toLocaleString('en-US')} ms</code>
      <code>{r.tokens?.toLocaleString('en-US') ?? (r.replay ? 0 : '—')} tokens</code>
      {r.replay ? (
        <span className="green row">
          <RotateCcw />
          $0 Replay
        </span>
      ) : r.cost != null ? (
        <code>${r.cost.toFixed(4)}</code>
      ) : null}
    </div>
  )
}
function Approval({ s }: { s: Session }) {
  const gate = s.run!.gate!
  const card = useRef<HTMLDivElement>(null)
  useEffect(() => {
    card.current?.scrollIntoView({ block: 'nearest' })
  }, [])
  const [now, set] = useState(Date.now())
  useEffect(() => {
    const t = setInterval(() => set(Date.now()), 250)
    return () => clearInterval(t)
  }, [])
  const sec = Math.max(0, Math.ceil((gate.deadline - now) / 1000))
  return (
    <div ref={card} className="approval" role="region" aria-label="Approval required">
      <div className="row between">
        <h2 className="row amber">
          <ShieldQuestion />
          {sec ? 'Approval required' : 'Approval expired'}
        </h2>
        <code>{sec}s</code>
      </div>
      <progress aria-label="Seconds left to approve" value={sec} max={60} />
      <pre tabIndex={0}>{gate.line}</pre>
      <p>{gate.reason}</p>
      <div className="row end wrap">
        <button onClick={() => s.reply(false)}>
          Deny <kbd>Esc</kbd>
        </button>
        <button className="primary" disabled={!sec} onClick={() => s.reply(true)}>
          <Check />
          Allow <kbd>⌥Y</kbd>
        </button>
      </div>
    </div>
  )
}
export function LiveRun({ s }: { s: Session }) {
  const [expanded, set] = useState(true)
  const r = s.run
  if (!r) return null
  const dry = r.mode === 'dry-run'
  return (
    <section className={'live ' + (s.hud ? '' : 'panel')}>
      <div className="row between wrap">
        <button className="plain" aria-expanded={expanded} onClick={() => set(!expanded)}>
          {expanded ? <ChevronUp /> : <ChevronDown />}
          {dry ? 'Dry-Run verdicts' : 'Run timeline'}
        </button>
        <div className="row">
          {!s.hud && <VerificationPill phase={r.phase} />}
          {!s.active && (
            <button className="icon" title="Dismiss" onClick={s.dismiss}>
              <X />
            </button>
          )}
        </div>
      </div>
      {expanded && <Telemetry run={r} />}
      {r.gate ? (
        <Approval key={r.gate.id} s={s} />
      ) : dry && r.tiles.length ? (
        <>
          <div className="verdicts" role="region" aria-label="Dry-run actions" tabIndex={0}>
            {r.tiles.map((step, i) => (
              <div className="row" key={i}>
                <span className={'pill ' + tone(step.verdict)}>
                  {step.verdict === 'confirm'
                    ? 'Ask first'
                    : step.verdict === 'allow'
                      ? 'Allow'
                      : step.verdict === 'block'
                        ? 'Block'
                        : step.verdict}
                </span>
                <div>
                  <code>{step.line}</code>
                  <p>{step.reason || 'Passed the safety gate.'}</p>
                </div>
              </div>
            ))}
          </div>
          {r.phase === 'Dry-Run' && (
            <div className="row between wrap">
              <small>No input sent</small>
              {r.external ? (
                <small>Run from the original window</small>
              ) : (
                <button
                  className="primary"
                  onClick={() =>
                    s.launch({ mode: 'act', task: r.task, replay: r.replay, steps: r.steps })
                  }
                >
                  Run it for real <ArrowUp />
                </button>
              )}
            </div>
          )}
        </>
      ) : (
        <p tabIndex={0}>
          {r.message || r.tiles.at(-1)?.line || r.task}
          {r.phase === 'Failed' && ' Check the target window and try again.'}
        </p>
      )}
    </section>
  )
}
export function useShortcuts(s: Session) {
  const last = useRef(0)
  useEffect(() => {
    function key(e: KeyboardEvent) {
      // Dismissing a step tooltip must never swallow the stop or deny shortcut.
      if (e.defaultPrevented && !(s.active && e.key === 'Escape')) return
      if (e.repeat || e.isComposing || document.querySelector('dialog[open]')) return
      if (e.key === 'Escape') {
        if (s.run?.gate) void s.reply(false)
        else if (s.active) {
          if (Date.now() - last.current < 650) void s.stop()
          last.current = Date.now()
        } else if (s.hud) {
          if (preview) s.switchView()
          else call('hide_hud').catch(s.fail)
        }
      }
      if (e.altKey && e.code === 'KeyY' && s.run?.gate) void s.reply(true)
      if (
        (e.metaKey || e.ctrlKey) &&
        e.key === 'Enter' &&
        document.activeElement?.id !== 'task' &&
        document.getElementById('task')
      ) {
        e.preventDefault()
        const run = document.getElementById('run-task')
        if (run) run.click()
        else document.getElementById('power-action')?.focus()
      }
    }
    window.addEventListener('keydown', key)
    return () => window.removeEventListener('keydown', key)
  }, [s])
}
