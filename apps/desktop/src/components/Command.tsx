import { useEffect, useState } from 'react'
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
    }
  }, [s.run?.id])
  const { active, daemon, hud, run } = s
  const submit = () => s.launch({ task: task.trim(), mode })
  return (
    <div className={'composer ' + (hud ? '' : 'panel')}>
      <div className="row prompt">
        <BrandMark size={31} />
        <input
          id="task"
          autoFocus={hud}
          aria-label="Task"
          placeholder={
            mode === 'point'
              ? 'Which control should I find?'
              : mode === 'chat'
                ? 'Ask Wingsuit…'
                : 'What would you like Wingsuit to do?'
          }
          value={task}
          onChange={(e) => setTask(e.target.value)}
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
      <div className="row tools">
        <div className="segments">
          {(Object.keys(modes) as LaunchMode[]).map((m) => (
            <button
              key={m}
              aria-pressed={m === mode}
              disabled={!preview && m === 'chat'}
              title={!preview && m === 'chat' ? 'Available in the CLI' : modes[m]}
              onClick={() => setMode(m)}
            >
              {modes[m]}
            </button>
          ))}
        </div>
        <label className="target row">
          <Monitor />
          <select
            aria-label="Target app or window"
            disabled={active}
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
        {!hud && <VerificationPill phase={daemon.connected ? run?.phase : 'Offline'} />}
        {s.needsRestart && !active ? (
          <button className="primary" disabled={s.busy} onClick={() => s.power('restart')}>
            {s.humanStopped ? 'Restart after Esc-Esc' : 'Restart to apply'}
          </button>
        ) : !daemon.connected ? (
          <button className="primary" disabled={s.busy} onClick={() => s.power('start')}>
            Start daemon
          </button>
        ) : active ? (
          <button className="danger" title="Stop run" onClick={s.stop}>
            <Square size={11} fill="currentColor" />
            Stop <kbd>Esc×2</kbd>
          </button>
        ) : (
          <button
            className="primary"
            disabled={s.busy}
            title="Run"
            onClick={() => (task.trim() ? submit() : document.getElementById('task')?.focus())}
          >
            <ArrowUp />
            Run <kbd>⌘↩</kbd>
          </button>
        )}
      </div>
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
  const [now, set] = useState(Date.now())
  useEffect(() => {
    const t = setInterval(() => set(Date.now()), 250)
    return () => clearInterval(t)
  }, [])
  const sec = Math.max(0, Math.ceil((gate.deadline - now) / 1000))
  return (
    <div className="approval">
      <div className="row between">
        <h2 className="row amber">
          <ShieldQuestion />
          Approval required
        </h2>
        <code>{sec}s</code>
      </div>
      <progress value={sec} max={60} />
      <pre>{gate.line}</pre>
      <p>{gate.reason}</p>
      <div className="row end">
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
      <div className="row between">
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
          <div className="verdicts">
            {r.tiles.map((step, i) => (
              <div className="row" key={i}>
                <span className={'pill ' + tone(step.verdict)}>would {step.verdict}</span>
                <div>
                  <code>{step.line}</code>
                  <p>{step.reason || 'Passed the safety gate.'}</p>
                </div>
              </div>
            ))}
          </div>
          {r.phase === 'Dry-Run' && (
            <div className="row between">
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
        <p>{r.message || r.tiles.at(-1)?.line || r.task}</p>
      )}
    </section>
  )
}
export function useShortcuts(s: Session) {
  useEffect(() => {
    let last = 0
    function key(e: KeyboardEvent) {
      if (e.repeat || document.querySelector('dialog[open]')) return
      if (e.key === 'Escape') {
        if (s.run?.gate) void s.reply(false)
        else if (s.active) {
          if (Date.now() - last < 650) void s.stop()
          last = Date.now()
        } else if (s.hud) {
          if (preview) s.switchView()
          else call('hide_hud').catch(s.fail)
        }
      }
      if (e.altKey && e.code === 'KeyY' && s.run?.gate) void s.reply(true)
      if ((e.metaKey || e.ctrlKey) && e.key === 'Enter' && document.activeElement?.id !== 'task') {
        document
          .getElementById('task')
          ?.dispatchEvent(new KeyboardEvent('keydown', { key: 'Enter', bubbles: true }))
      }
    }
    window.addEventListener('keydown', key)
    return () => window.removeEventListener('keydown', key)
  }, [s])
}
