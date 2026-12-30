import { useState, useRef } from 'react'
import {
  Check,
  Cloud,
  FileLock2,
  HardDrive,
  Link2,
  NotebookPen,
  Pencil,
  Plus,
  ShieldCheck,
  Trash2,
} from 'lucide-react'
import { useInitialLoad } from '../components/LoadState'
import { Dialog } from '../components/Dialog'
import { tone } from '../components/MicroTileGrid'
import { preview, query } from '../lib/tauri'
import type { Session } from '../lib/session'
import { localConfig } from './System'

type Rule = { app: string; action: string; label: string; effect: string }
type Note = { app: string; tip: string }
type Data = { strict: boolean; rules: Rule[]; notes: Note[]; audit: string[]; privacy: string }
const blank = { app: '', action: '', label: '', effect: 'confirm' }
let sample: Data = {
  strict: false,
  rules: [
    { app: 'Mail', action: 'click', label: 'Send', effect: 'confirm' },
    { app: 'Safari', action: 'click', label: 'Delete account', effect: 'block' },
    { app: 'Notes', action: 'click', label: 'Done', effect: 'allow' },
  ],
  notes: [{ app: 'Calendar', tip: 'Use the Work calendar for design reviews.' }],
  audit: [
    '14:32:08   click 8             allow',
    '14:32:07   fill 5 [redacted]   allow',
    '14:32:06   click 3             allow',
  ],
  privacy: '',
}
const actions = [
  'click',
  'hover',
  'fill',
  'select',
  'type',
  'key',
  'menu',
  'scroll',
  'drag',
  'open',
  'url',
]
export function Safety({ s }: { s: Session }) {
  const [data, set] = useState<Data>(
    preview ? sample : { strict: false, rules: [], notes: [], audit: [], privacy: '' },
  )
  const [rule, editRule] = useState<Rule>(blank)
  const [note, editNote] = useState<Note>({ app: '', tip: '' })
  const [modal, show] = useState('')
  const [index, select] = useState(-1)
  const [verified, verify] = useState('')
  const [confirm, type] = useState('')
  const [problem, warn] = useState('')
  const [saving, busy] = useState(false)
  const { rules, notes, strict, audit } = data
  function change(next: Partial<Data>) {
    const updated = { ...data, ...next }
    if (preview) sample = updated
    set(updated)
  }
  async function refresh() {
    const [raw, log, privacy] = await Promise.all([
      query('config', 'list'),
      query('audit', 'show'),
      query('privacy'),
    ])
    const rows = raw.split('\n')
    set({
      strict: rows.includes('strict_safety = true'),
      privacy,
      audit: log ? [log] : [],
      rules: rows
        .filter((r) => r.startsWith('rule '))
        .map((r) => ({
          effect: r.slice(5).split(':')[0],
          app: r.match(/app "(.*?)"/)?.[1] || '',
          action: r.match(/action (\w+)/)?.[1] || '',
          label: r.match(/label "(.*?)"/)?.[1] || '',
        })),
      notes: rows.flatMap((r) => {
        const match = r.match(/^note for (.*?): (.*)$/)
        return match ? [{ app: match[1], tip: match[2] }] : []
      }),
    })
  }
  const appInput = useRef<HTMLInputElement>(null)
  const noteInput = useRef<HTMLInputElement>(null)
  const pending = useInitialLoad('safety settings', refresh)
  if (pending) return pending
  function open(kind: string, i = -1) {
    show(kind)
    select(i)
    warn('')
    type('')
    editRule(rules[i] || blank)
    editNote(notes[i] || { app: '', tip: '' })
  }
  async function save() {
    busy(true)
    try {
      if (preview && modal === 'delete rule') change({ rules: rules.filter((_, i) => i !== index) })
      if (preview && modal === 'delete note') change({ notes: notes.filter((_, i) => i !== index) })
      if (modal === 'Purge') {
        if (!preview || confirm !== 'PURGE') return
        change({ audit: [] })
        verify('')
      }
      if (modal === 'rule') {
        const entry = { ...rule, label: rule.label.trim(), app: rule.app.trim() }
        if (!entry.app && !entry.action && !entry.label)
          throw Error('Enter an app, action or label.')
        if (!preview)
          await query(
            'config',
            'rules',
            'add',
            ...Object.entries(entry).flatMap(([k, v]) => (v ? ['--' + k, v] : [])),
          )
        else change({ rules: [...rules.filter((_, i) => i !== index), entry] })
      }
      if (modal === 'note') {
        const app = note.app.trim(),
          tip = note.tip.trim()
        const remaining = notes.filter((_, i) => i !== index),
          apps = remaining.map((n) => n.app.toLowerCase())
        if (!app || !tip) throw Error('Enter an app and a note.')
        if (
          new Set([...apps, app.toLowerCase()]).size > 10 ||
          apps.filter((a) => a === app.toLowerCase()).length >= 5
        )
          throw Error('Remove a note first. You can save up to 5 notes each for 10 apps.')
        if (!preview) await query('config', 'note', app, tip)
        else change({ notes: [...remaining, { app, tip }] })
      }
      if (!preview) await refresh()
      show('')
    } catch (e) {
      warn(e instanceof Error ? e.message : String(e))
      const field = modal === 'note' && note.app.trim() && !note.tip.trim() ? noteInput : appInput
      field.current?.focus()
    } finally {
      busy(false)
    }
  }
  const isRule = modal === 'rule'
  const deleting = modal.startsWith('delete')
  const destructive = deleting || modal === 'Purge'
  const remote = localConfig.base_url
    ? !/^https?:\/\/(localhost|127\.0\.0\.1|\[::1\])(:\d+)?(\/|$)/.test(localConfig.base_url)
    : !localConfig.model.startsWith('ollama:')
  return (
    <>
      <section className="panel block privacy">
        <div className="row between">
          <h2 className="row">
            <FileLock2 />
            Where your data goes
          </h2>
        </div>
        {preview ? (
          <div className="flows">
            <div className="row">
              <HardDrive />
              <div>
                <strong>Stored locally</strong>
                <p>Workflows, safety rules, notes and the audit log.</p>
              </div>
            </div>
            <div className="row">
              {remote ? <Cloud /> : <HardDrive />}
              <div>
                <strong>
                  {remote ? 'Provider' : 'Local model'} · {localConfig.model || 'Default'}
                </strong>
                <p>Receives tasks, screen text, relevant notes and requested images.</p>
              </div>
            </div>
          </div>
        ) : (
          <pre tabIndex={0}>{data.privacy || 'Reading provider settings…'}</pre>
        )}
      </section>
      <section className="panel">
        <div className="item row between">
          <div>
            <strong>Strict safety</strong>
            <p>Check low-risk actions too. If no safety model is set, you approve changes.</p>
          </div>
          <button
            role="switch"
            aria-label="Strict safety"
            aria-checked={strict}
            className="switch"
            onClick={async () => {
              try {
                if (!preview) await query('config', 'set', 'strict_safety', String(!strict))
                change({ strict: !strict })
              } catch (e) {
                s.fail(e)
              }
            }}
          >
            <i />
          </button>
        </div>
        <div className="item">
          <div className="row between">
            <h2 className="row">
              <ShieldCheck />
              Safety rules
            </h2>
            <button onClick={() => open('rule')}>
              <Plus />
              Add rule
            </button>
          </div>
          <p>
            Allow applies only when Wingsuit is unsure. Risky actions still need approval. Blocked
            actions stay blocked.
          </p>
          {!rules.length && (
            <p>Add a rule to ask before a specific action, such as sending mail.</p>
          )}
          {rules.map((r, i) => (
            <div className="entry row" key={i}>
              <span className={'pill ' + tone(r.effect)}>{r.effect}</span>
              <strong>{r.app || 'Any app'}</strong>
              <code>
                {r.action} {r.label && '“' + r.label + '”'}
              </code>
              {preview && (
                <div className="row actions">
                  <button className="icon" title="Edit rule" onClick={() => open('rule', i)}>
                    <Pencil />
                  </button>
                  <button
                    className="icon red"
                    title="Delete rule"
                    onClick={() => open('delete rule', i)}
                  >
                    <Trash2 />
                  </button>
                </div>
              )}
            </div>
          ))}
        </div>
      </section>
      <section className="panel block">
        <div className="row between">
          <h2 className="row">
            <NotebookPen />
            Per-app notes
          </h2>
          <button onClick={() => open('note')}>
            <Plus />
            Add note
          </button>
        </div>
        {!notes.length && <p>Add a note to tell Wingsuit how you use an app.</p>}
        {notes.map((n, i) => (
          <div className="entry row" key={i}>
            <strong>{n.app}</strong>
            <p className="grow">{n.tip}</p>
            {preview && (
              <div className="row actions">
                <button className="icon" title="Edit note" onClick={() => open('note', i)}>
                  <Pencil />
                </button>
                <button
                  title="Delete note"
                  className="icon red"
                  onClick={() => open('delete note', i)}
                >
                  <Trash2 />
                </button>
              </div>
            )}
          </div>
        ))}
        <small>10 apps · 5 notes per app · 200 characters each</small>
        {!preview && (
          <p>
            Individual edits and deletions are unavailable in the CLI. Restart the daemon after
            changing defaults.
          </p>
        )}
      </section>
      <section className="panel block">
        <div className="row between wrap">
          <h2 className="row">
            <Link2 />
            Audit log
          </h2>
          <div className="row">
            <button
              disabled={!audit.length}
              onClick={async () => {
                try {
                  verify(preview ? 'Preview log verified' : await query('audit', 'verify'))
                } catch (e) {
                  verify('')
                  s.fail(e)
                }
              }}
            >
              <Check />
              Verify log
            </button>
            <button
              className="red"
              disabled={!preview || !audit.length}
              title={preview ? 'Purge' : 'Unavailable in this CLI'}
              onClick={() => open('Purge')}
            >
              Purge
            </button>
          </div>
        </div>
        {verified && <strong className="green">{verified}</strong>}
        <pre tabIndex={0}>{audit.join('\n') || 'Run a task to add entries to the log.'}</pre>
      </section>
      {modal && (
        <Dialog
          title={
            deleting
              ? modal === 'delete rule'
                ? 'Delete rule?'
                : 'Delete note?'
              : modal === 'Purge'
                ? 'Purge audit log?'
                : (index === -1 ? 'Add ' : 'Edit ') + modal
          }
          close={() => show('')}
        >
          {deleting ? (
            <p>
              Remove{' '}
              {modal === 'delete rule'
                ? (rule.app || 'Any app') +
                  ' · ' +
                  rule.effect +
                  ' ' +
                  rule.action +
                  ' ' +
                  rule.label
                : note.app + ' · ' + note.tip}
              ? This can’t be undone.
            </p>
          ) : modal === 'Purge' ? (
            <label>
              Type PURGE to erase all preview entries. This cannot be undone.
              <input value={confirm} onChange={(e) => type(e.target.value)} />
            </label>
          ) : isRule ? (
            <>
              <label>
                Effect
                <select
                  value={rule.effect}
                  onChange={(e) => editRule({ ...rule, effect: e.target.value })}
                >
                  {['block', 'confirm', 'allow'].map((v) => (
                    <option key={v}>{v}</option>
                  ))}
                </select>
              </label>
              {rule.effect === 'allow' && (
                <p className="amber">
                  Use the exact control label. Risky and blocked actions keep their safeguards.
                </p>
              )}
              <label>
                App
                <input
                  maxLength={200}
                  ref={appInput}
                  aria-invalid={!!problem}
                  aria-describedby={problem ? 'form-error' : undefined}
                  value={rule.app}
                  onChange={(e) => editRule({ ...rule, app: e.target.value })}
                />
              </label>
              <label>
                Action
                <select
                  value={rule.action}
                  onChange={(e) => editRule({ ...rule, action: e.target.value })}
                >
                  <option value="">Any action</option>
                  {actions.map((v) => (
                    <option key={v}>{v}</option>
                  ))}
                </select>
              </label>
              <label>
                Label
                <input
                  maxLength={200}
                  value={rule.label}
                  onChange={(e) => editRule({ ...rule, label: e.target.value })}
                />
              </label>
            </>
          ) : (
            <>
              <label>
                App
                <input
                  maxLength={200}
                  ref={appInput}
                  aria-invalid={!!problem && !note.app.trim()}
                  aria-describedby={problem ? 'form-error' : undefined}
                  value={note.app}
                  onChange={(e) => editNote({ ...note, app: e.target.value })}
                />
              </label>
              <label>
                Note · {note.tip.length}/200
                <input
                  maxLength={200}
                  ref={noteInput}
                  aria-invalid={!!problem && !note.tip.trim()}
                  aria-describedby={problem ? 'form-error' : undefined}
                  value={note.tip}
                  onChange={(e) => editNote({ ...note, tip: e.target.value })}
                />
              </label>
            </>
          )}
          {problem && (
            <p id="form-error" role="alert" className="red">
              {problem}
            </p>
          )}
          <div className="row end">
            <button onClick={() => show('')}>Cancel</button>
            <button
              disabled={saving || (modal === 'Purge' && confirm !== 'PURGE')}
              className={destructive ? 'danger' : 'primary'}
              onClick={save}
            >
              {saving
                ? 'Saving…'
                : deleting
                  ? modal === 'delete rule'
                    ? 'Delete rule'
                    : 'Delete note'
                  : modal === 'Purge'
                    ? 'Purge log'
                    : 'Save'}
            </button>
          </div>
        </Dialog>
      )}
    </>
  )
}
