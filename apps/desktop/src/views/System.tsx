import { useState, useEffect, useRef } from 'react'
import {
  ArrowUpRight,
  Check,
  Cpu,
  Download,
  Eye,
  Keyboard,
  Lock,
  Mic,
  Monitor,
  RotateCcw,
  Server,
  Terminal,
} from 'lucide-react'
import { call, exportDoctorReport, preview, query } from '../lib/tauri'
import { useInitialLoad } from '../components/LoadState'
import type { Session } from '../lib/session'

type Finding = { name: string; status: string; text: string; fix?: string }
function useChecks(s: Session) {
  const [data, set] = useState<Finding[]>([])
  const [loading, busy] = useState(true)
  const [failed, fail] = useState(false)
  async function refresh() {
    busy(true)
    fail(false)
    try {
      set(JSON.parse(await query('doctor', '--json')).checks)
    } catch (e) {
      fail(true)
      set([])
      s.fail(e)
    } finally {
      busy(false)
    }
  }
  useEffect(() => {
    refresh()
  }, [])
  const warning = failed && (
    <p role="alert" className="amber">
      Checks couldn’t finish. Check the Wingsuit installation and scan again.
    </p>
  )
  return {
    data,
    warning,
    failed,
    find: (name: string) => data.find((d) => d.name === name),
    refresh,
    loading,
  }
}
const permissions = [
  ['accessibility', 'Accessibility', Eye, 'Read controls and perform actions'],
  ['screen-recording', 'Screen Recording', Monitor, 'Capture the screen when needed'],
  ['input-monitoring', 'Input Monitoring', Keyboard, 'Detect manual input and stop shortcuts'],
  ['microphone', 'Microphone', Mic, 'Optional for voice commands'],
] as const
export function Doctor({ s }: { s: Session }) {
  const { data, refresh, find, loading, failed, warning } = useChecks(s)
  const [saved, setSaved] = useState('')
  const [saving, setSaving] = useState(false)
  async function exportReport() {
    setSaving(true)
    setSaved('')
    try {
      setSaved((await exportDoctorReport(data)) || 'wingsuit-doctor.json')
    } catch (e) {
      s.fail(e)
    } finally {
      setSaving(false)
    }
  }
  return (
    <>
      <div className="row between">
        <h2>macOS permissions</h2>
        <button disabled={loading} onClick={refresh}>
          <RotateCcw />
          {loading ? 'Checking…' : 'Recheck'}
        </button>
      </div>
      {warning}
      <section className="panel permissions" aria-busy={loading}>
        {permissions.map(([pane, label, Icon, copy]) => {
          const status = find(pane.replaceAll('-', '_'))?.status
          const granted = status === 'ok'
          return (
            <div className="item row wrap" key={label}>
              <Icon />
              <div className="grow">
                <strong>{label}</strong>
                <p>{copy}</p>
              </div>
              <span
                className={'pill ' + (loading || failed ? 'neutral' : granted ? 'green' : 'amber')}
              >
                {granted && !loading && <Check />}
                {loading
                  ? 'Checking…'
                  : failed
                    ? 'Unknown'
                    : granted
                      ? 'Granted'
                      : status || preview
                        ? 'Not granted'
                        : 'Unknown'}
              </span>
              <button
                aria-label={(preview ? 'Simulate change' : 'System Settings') + ' for ' + label}
                disabled={loading}
                onClick={() =>
                  call('open_macos_settings', { pane })
                    .then(() => {
                      if (preview) refresh()
                    })
                    .catch(s.fail)
                }
              >
                {preview ? 'Simulate change' : 'System Settings'}
                <ArrowUpRight />
              </button>
            </div>
          )
        })}
      </section>
      <section className="panel block">
        <h2>Diagnostic report</h2>
        <p>
          {preview
            ? 'Export check names and statuses only.'
            : 'Save a fresh report to Downloads without keys, your home folder or your user name.'}
        </p>
        {data
          .filter((d) => d.status === 'fail')
          .map((d) => (
            <p className="amber" key={d.name}>
              {d.name} · {d.fix || 'Check the settings and try again.'}
            </p>
          ))}
        <button disabled={loading || saving || !data.length} onClick={exportReport}>
          <Download />
          {saving ? 'Saving…' : 'Export redacted report'}
        </button>
        {saved && (
          <p role="status">
            {preview ? 'Downloaded' : 'Saved to'} {saved}
          </p>
        )}
      </section>
    </>
  )
}
const servers = [
  ['ollama', 'Ollama', 11434],
  ['lmstudio', 'LM Studio', 1234],
  ['llamacpp', 'llama.cpp', 8080],
] as const
export const localConfig = {
  model: 'ollama:qwen3:8b',
  decider: 'heuristic',
  base_url: 'http://127.0.0.1:11434/v1',
}
type Config = typeof localConfig
function address(url: string) {
  if (!url) return 'Provider default'
  if (url.includes('?') || url.includes('#') || url.includes('\\') || /\s/.test(url)) return ''
  try {
    const u = new URL(url)
    if (u.username || u.password || u.hash || u.search || !/^https?:$/.test(u.protocol)) return ''
    if (['localhost', '127.0.0.1', '[::1]'].includes(u.hostname)) return 'Loopback'
    return u.protocol === 'https:' ? 'HTTPS' : ''
  } catch {
    return ''
  }
}
export function Models({ s }: { s: Session }) {
  const { find, refresh, loading, failed, warning } = useChecks(s)
  const [form, set] = useState<Config>(
    preview ? localConfig : { model: '', decider: '', base_url: '' },
  )
  const [saved, mark] = useState(false)
  const keys = Object.keys(form) as (keyof Config)[]
  const urlInput = useRef<HTMLInputElement>(null)
  const [saving, setSaving] = useState(false)
  const pending = useInitialLoad('model settings', async () => {
    const [model, decider, base_url] = await Promise.all(keys.map((k) => query('config', 'get', k)))
    set({ model, decider, base_url })
  })
  if (pending) return pending
  function edit(patch: Partial<Config>) {
    mark(false)
    set({ ...form, ...patch })
  }
  async function save() {
    if (!safe) return urlInput.current?.focus()
    setSaving(true)
    try {
      if (preview) Object.assign(localConfig, form)
      else for (const k of keys) await query('config', 'set', k, form[k])
      mark(true)
    } catch (e) {
      s.fail(e)
    } finally {
      setSaving(false)
    }
  }
  const safe = address(form.base_url)
  return (
    <>
      <div className="row between">
        <h2>Local model servers</h2>
        <button disabled={loading} onClick={refresh}>
          <RotateCcw />
          {loading ? 'Scanning…' : 'Rescan'}
        </button>
      </div>
      {warning}
      <div className="servers">
        {servers.map(([id, name, port]) => {
          const check = find('server.' + id),
            online = check?.status === 'ok'
          const model = online ? check.text.split('models: ').at(-1)?.split(',')[0] : ''
          return (
            <button
              className="panel"
              disabled={!online || saving || loading}
              aria-pressed={online && form.base_url === 'http://127.0.0.1:' + port + '/v1'}
              key={id}
              onClick={() =>
                edit({
                  base_url: 'http://127.0.0.1:' + port + '/v1',
                  model:
                    (id === 'ollama' ? 'ollama:' : 'openai:') +
                    (model?.includes('running at') ? '' : model),
                })
              }
            >
              <span className="row between">
                <Server />
                <i className={'dot ' + (online ? 'green' : 'neutral')} />
              </span>
              <strong>{name}</strong>
              <code>
                :{port} ·{' '}
                {loading ? 'Scanning…' : failed ? 'Unknown' : online ? 'Available' : 'Offline'}
              </code>
              {online && <small>{check.text}</small>}
            </button>
          )
        })}
      </div>
      <div className="panel block">
        <h2 className="row">
          <Terminal />
          CLI subscriptions
        </h2>
        <div className="row wrap">
          {['claude', 'codex', 'agy'].map((cli, i) => {
            const ok = find('cli.' + cli)?.status === 'ok'
            return (
              <button
                key={cli}
                disabled={!ok || saving || loading}
                onClick={() =>
                  edit({ model: cli + '-cli:' + ['haiku', 'gpt-6-luna', 'auto'][i], base_url: '' })
                }
              >
                <i className={'dot ' + (ok ? 'green' : 'neutral')} />
                {cli}-cli{!ok && !loading && (failed ? ' · Unknown' : ' · Unavailable')}
              </button>
            )
          })}
        </div>
      </div>
      <section className="panel block">
        <h2 className="row">
          <Cpu />
          Model defaults
        </h2>
        <div className="fields">
          {keys.map((key, i) => (
            <label key={key}>
              {['Active model', 'Safety decider', 'Base URL'][i]}
              <input
                ref={key === 'base_url' ? urlInput : undefined}
                aria-invalid={key === 'base_url' && !safe}
                aria-describedby={key === 'base_url' && !safe ? 'url-error' : undefined}
                disabled={saving}
                spellCheck={false}
                value={form[key]}
                placeholder="Default"
                onChange={(e) => edit({ [key]: e.target.value })}
              />
            </label>
          ))}
        </div>
        <div className="row between wrap">
          {safe ? (
            <span className="pill green">
              <Lock />
              {safe === 'Loopback' ? 'Local address' : safe}
            </span>
          ) : (
            <p role="alert" id="url-error" className="red">
              Use localhost or HTTPS. Remove credentials, query strings and fragments.
            </p>
          )}
          <button disabled={saving} className="primary" onClick={save}>
            {saving ? (
              'Saving…'
            ) : saved ? (
              <>
                <Check />
                Saved
              </>
            ) : (
              'Save defaults'
            )}
          </button>
        </div>
        <p>
          Restart the daemon to apply changes. Environment variables can override these settings.
          Keep API keys there.
        </p>
      </section>
    </>
  )
}
