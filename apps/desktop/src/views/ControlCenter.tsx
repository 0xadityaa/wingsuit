import { useEffect, useState, useRef } from 'react'
import {
  Activity,
  ArrowUpRight,
  CalendarDays,
  ChevronRight,
  ChevronsUpDown,
  Contact,
  FileText,
  Folder,
  History,
  LayoutGrid,
  Mail,
  Menu,
  PanelTop,
  Power,
  RotateCcw,
  ShieldCheck,
  Workflow,
  Cpu,
  Stethoscope,
  X,
} from 'lucide-react'
import { Dialog } from '../components/Dialog'
import { Preview, Theme } from '../components/Appearance'
import { preview, type Tab } from '../lib/tauri'
import type { Session } from '../lib/session'
import { BrandMark } from '../components/BrandMark'
import { VerificationPill } from '../components/VerificationPill'
import { StateInspector } from '../components/StateInspector'
import { Command, LiveRun, Telemetry } from '../components/Command'
import { Workflows } from './Workflows'
import { Models, Doctor } from './System'
import { Safety } from './Safety'

const tabs = {
  overview: ['Overview', LayoutGrid],
  workflows: ['Workflows & Recipes', Workflow],
  models: ['Models & Local', Cpu],
  safety: ['Safety & Privacy', ShieldCheck],
  doctor: ['Permissions & Doctor', Stethoscope],
} as const
function Daemon({ s }: { s: Session }) {
  const d = s.daemon
  const [open, set] = useState(false)
  const online = d.connected || d.pid !== null
  return (
    <div className="daemon">
      <button className="plain" aria-expanded={open} onClick={() => set(!open)}>
        <i
          className={
            d.connected ? 'dot green' : s.checking || s.reconnecting ? 'dot amber' : 'dot red'
          }
        />
        {s.checking || s.reconnecting
          ? s.connection + '…'
          : d.connected
            ? 'Daemon online'
            : 'Daemon offline'}
        <div className="grow" />
        <ChevronsUpDown />
      </button>
      {open && (
        <code>
          {d.url || 'Disconnected'}
          {d.pid ? ' · PID ' + d.pid : ''} {d.mode}
        </code>
      )}
      <div className="row">
        <button disabled={s.busy || s.checking} onClick={() => s.power(online ? 'stop' : 'start')}>
          <Power />
          {online ? 'Stop' : 'Start'}
        </button>
        <button disabled={s.busy || !online} onClick={() => s.power('restart')}>
          <RotateCcw />
          Restart
        </button>
      </div>
    </div>
  )
}
function Recent({ s }: { s: Session }) {
  const [chosen, setChosen] = useState('')
  const [filter, setFilter] = useState('All runs')
  const runs = s.history.filter(
    (r) => filter === 'All runs' || (filter === 'Replay' ? r.replay : r.phase === filter),
  )
  return (
    <section className="recent">
      <div className="row between">
        <h2 className="row">
          <History />
          Recent runs
        </h2>
        <label className="filter row">
          <select
            aria-label="Filter runs"
            value={filter}
            onChange={(e) => setFilter(e.target.value)}
          >
            {['All runs', 'Verified', 'Dry-Run', 'Replay', 'Failed', 'Stopped'].map((v) => (
              <option key={v}>{v}</option>
            ))}
          </select>
          <ChevronsUpDown />
        </label>
      </div>
      <div className="panel">
        {!runs.length && (
          <p className="empty">
            {s.history.length ? (
              <>
                No matching runs.{' '}
                <button className="link" onClick={() => setFilter('All runs')}>
                  Show all runs
                </button>
              </>
            ) : (
              'Run a task above to see its steps here.'
            )}
          </p>
        )}
        {runs.map((r) => {
          const minutes = Math.floor((Date.now() - r.started) / 60000)
          const Icon = /schedule/i.test(r.task)
            ? CalendarDays
            : /folder/i.test(r.task)
              ? Folder
              : /mail/i.test(r.task)
                ? Mail
                : /contact/i.test(r.task)
                  ? Contact
                  : FileText
          return (
            <div key={r.id} className="record">
              <div className="runrow">
                <button
                  className="plain taskname"
                  aria-expanded={chosen === r.id}
                  onClick={() => setChosen(chosen === r.id ? '' : r.id)}
                >
                  <span
                    className={
                      'appicon ' +
                      (Icon === CalendarDays
                        ? 'red'
                        : Icon === Contact
                          ? 'amber'
                          : Icon === FileText
                            ? 'purple'
                            : 'blue')
                    }
                  >
                    <Icon />
                  </span>
                  <strong>{r.task}</strong>
                </button>
                <Telemetry run={r} />
                <VerificationPill phase={r.phase} />
                <small>
                  {minutes < 1
                    ? 'Just now'
                    : minutes < 60
                      ? minutes + 'm ago'
                      : Math.floor(minutes / 60) + 'h ago'}
                </small>
                <button
                  className="icon"
                  title="Run details"
                  aria-label={'Run details for ' + r.task}
                  aria-expanded={chosen === r.id}
                  onClick={() => setChosen(chosen === r.id ? '' : r.id)}
                >
                  <ChevronRight />
                </button>
              </div>
              {chosen === r.id && (
                <div className="detail">
                  <strong>{r.task}</strong>
                  <p>{r.message}</p>
                  {r.tiles.map((t, i) => (
                    <code key={i}>
                      {t.line} · {t.verdict} · {t.ms} ms
                    </code>
                  ))}
                </div>
              )}
            </div>
          )
        })}
      </div>
    </section>
  )
}
export function ControlCenter({ s }: { s: Session }) {
  const [menu, setMenu] = useState(false)
  const { tab } = s
  const heading = useRef<HTMLHeadingElement>(null)
  const previous = useRef(tab)
  useEffect(() => {
    const compact = matchMedia('(max-width: 990px)')
    const close = () => setMenu(false)
    compact.addEventListener('change', close)
    return () => compact.removeEventListener('change', close)
  }, [])
  useEffect(() => {
    document.title = tabs[tab][0] + ' · Wingsuit'
    if (previous.current !== tab) heading.current?.focus()
    previous.current = tab
    window.scrollTo(0, 0)
    setMenu(false)
  }, [tab])
  const sidebar = (
    <aside className={menu ? 'visible' : ''}>
      <div className="brand row">
        <BrandMark size={34} />
        Wingsuit <code>v{s.version || '2'}</code>
        <button className="mobile icon" title="Close sidebar" onClick={() => setMenu(false)}>
          <X />
        </button>
      </div>
      <nav>
        {(Object.keys(tabs) as Tab[]).map((t) => {
          const [name, Icon] = tabs[t]
          return (
            <button
              key={t}
              aria-current={tab === t ? 'page' : undefined}
              onClick={() => {
                s.setTab(t)
                setMenu(false)
              }}
            >
              <Icon />
              {name}
            </button>
          )
        })}
      </nav>
      <div className="grow" />
      {s.active && tab !== 'overview' && (
        <button onClick={() => s.setTab('overview')}>
          <Activity />
          View live run
          <ArrowUpRight />
        </button>
      )}
      <Daemon s={s} />
      <div className="row between appearance">
        Appearance
        <Theme />
      </div>
    </aside>
  )
  return (
    <div className={preview ? 'shell' : 'shell native'}>
      <a className="skip" href="#content">
        Skip to content
      </a>
      {!preview && <div className="drag" data-tauri-drag-region="" />}
      {menu ? (
        <Dialog title="Navigation" drawer close={() => setMenu(false)}>
          {sidebar}
        </Dialog>
      ) : (
        sidebar
      )}
      <main id="content" tabIndex={-1} className="main">
        <header className="row">
          <button
            className="mobile icon"
            title="Open sidebar"
            aria-haspopup="dialog"
            onClick={() => setMenu(true)}
          >
            <Menu />
          </button>
          <h1 ref={heading} tabIndex={-1}>
            {tabs[tab][0]}
          </h1>
          <Preview />
          <button title={preview ? 'Preview HUD' : 'Toggle HUD'} onClick={s.switchView}>
            <PanelTop />
            <span>{preview ? 'Preview HUD' : 'Toggle HUD'}</span>
          </button>
        </header>
        {tab === 'overview' ? (
          <>
            <Command s={s} />
            <LiveRun s={s} />
            <StateInspector />
            <Recent s={s} />
          </>
        ) : (
          <>
            {s.run?.gate && <LiveRun s={s} />}
            {tab === 'workflows' ? (
              <Workflows s={s} />
            ) : tab === 'safety' ? (
              <Safety s={s} />
            ) : tab === 'models' ? (
              <Models s={s} />
            ) : (
              <Doctor s={s} />
            )}
          </>
        )}
      </main>
    </div>
  )
}
