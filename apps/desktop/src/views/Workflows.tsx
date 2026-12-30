import { useEffect, useState } from 'react'
import {
  ArrowUpRight,
  CalendarDays,
  Contact,
  Download,
  Folder,
  Import,
  Mail,
  Play,
  RotateCcw,
  Trash2,
  Workflow,
} from 'lucide-react'
import { useInitialLoad } from '../components/LoadState'
import { Dialog } from '../components/Dialog'
import { preview, query, download } from '../lib/tauri'
import type { Session } from '../lib/session'

type Item = {
  name: string
  app: string
  steps: string[]
  count: number
  recipe?: boolean
  vars: string[]
}
let examples: Item[] = [
  {
    name: 'Add a new contact',
    app: 'Contacts',
    vars: ['name', 'email'],
    count: 4,
    steps: ['click 4', 'fill 7 "{{name}}"', 'fill 8 "{{email}}"', 'click 12'],
  },
  {
    name: 'Schedule a review',
    app: 'Calendar',
    vars: ['title', 'date'],
    count: 4,
    steps: ['click 2', 'fill 6 "{{title}}"', 'fill 7 "{{date}}"', 'click 9'],
  },
  {
    name: 'Draft a follow-up',
    app: 'Mail',
    vars: ['recipient'],
    count: 2,
    steps: ['click 2', 'fill 8 "{{recipient}}"'],
  },
  {
    name: 'Organize Downloads',
    app: 'Finder',
    recipe: true,
    vars: [],
    count: 3,
    steps: ['click 3', 'key cmd+a', 'click 8'],
  },
  {
    name: 'Open inbox',
    app: 'Mail',
    recipe: true,
    vars: [],
    count: 2,
    steps: ['click 4', 'click 9'],
  },
]
const icons: Record<string, typeof Contact> = {
  Contacts: Contact,
  Calendar: CalendarDays,
  Mail,
  Finder: Folder,
}
function parse(list: string, recipe = false): Item[] {
  return list.split('\n').flatMap((row) => {
    const m = recipe
      ? row.match(/^\d+\. (.*?): (.*)  \((\d+) steps/)
      : row.match(/^(.*?)  \((.*), (\d+) steps\)/)
    return m
      ? [
          {
            name: m[recipe ? 2 : 1],
            app: m[recipe ? 1 : 2],
            count: +m[3],
            steps: [],
            vars: Array.from(row.matchAll(/--var (\w+)=/g), (v) => v[1]),
            recipe,
          },
        ]
      : []
  })
}
const placeholders = new Map([
  ['name', 'Alex Kim'],
  ['email', 'alex@example.com'],
  ['title', 'Design review'],
  ['recipient', 'Alex'],
  ['date', 'Friday'],
])
const quote = (value: string) => "'" + value.replaceAll("'", "'\\''") + "'"
export function Workflows({ s }: { s: Session }) {
  const [items, set] = useState(preview ? examples : [])
  const [index, select] = useState(0)
  const [modal, show] = useState('')
  const [path, setPath] = useState('')
  const [values, edit] = useState<Record<string, string>>({})
  const [output, setOutput] = useState('')
  const item = items[index]
  async function refresh() {
    const [a, b] = await Promise.all([query('workflow', 'list'), query('recipes', 'list')])
    set([...parse(a), ...parse(b, true)])
  }
  const pending = useInitialLoad('workflows and recipes', refresh)
  const [problem, warn] = useState('')
  const [saving, busy] = useState(false)
  useEffect(() => {
    setOutput('')
    let current = true
    if (item && !preview && !item.recipe) {
      setOutput('Loading steps…')
      query('workflow', 'show', item.name)
        .then((v) => {
          if (current) setOutput(v)
        })
        .catch(() => {
          if (current) setOutput('Couldn’t load steps. Select another workflow, then try again.')
        })
    }
    return () => {
      current = false
    }
  }, [item])
  if (pending) return pending
  function close() {
    show('')
    warn('')
    setPath('')
  }
  function choose(i: number) {
    select(i)
    edit({})
  }
  async function perform(file?: File) {
    busy(true)
    warn('')
    try {
      if (preview) {
        if (modal === 'Import' && file) {
          const data: Item = JSON.parse(await file.text())
          if (
            !data ||
            typeof data.name !== 'string' ||
            !data.name.trim() ||
            typeof data.app !== 'string' ||
            ![data.vars, data.steps].every(
              (a) => Array.isArray(a) && a.length < 200 && a.every((v) => typeof v === 'string'),
            ) ||
            !data.steps.length
          )
            throw Error('Choose a Wingsuit preview workflow JSON file.')
          examples = [
            {
              name: data.name,
              app: data.app,
              steps: data.steps,
              count: data.steps.length,
              vars: [...new Set(data.vars)],
            },
            ...items,
          ]
        } else if (modal === 'Delete') examples = items.filter((_, i) => i !== index)
        set(examples)
      } else {
        if (modal === 'Import') await query('workflow', 'import', path)
        if (modal === 'Export') await query('workflow', 'export', item.name, path)
        if (modal === 'Delete')
          await query(item.recipe ? 'recipes' : 'workflow', 'delete', item.name)
        await refresh()
      }
      choose(0)
      close()
    } catch (e) {
      warn(
        preview
          ? 'Choose a JSON file exported from the workflow preview.'
          : String(e) + ' Check the file and try again.',
      )
    } finally {
      busy(false)
    }
  }
  const missing = item?.vars.some((v) => !Object.hasOwn(values, v) || !values[v].trim())
  const resolve = (line: string) =>
    line.replace(/{{(\w+)}}/g, (match, key) => (Object.hasOwn(values, key) && values[key]) || match)
  function start(dry: boolean) {
    if (!preview) {
      const command = [
        'wingsuit workflow run',
        quote(item.name),
        ...item.vars.map((v) => '--var ' + quote(v + '=' + values[v])),
        dry ? '--dry-run' : '',
      ].join(' ')
      setOutput('Run in Terminal\n' + command)
      return
    }
    s.launch({
      task: item.name,
      mode: dry ? 'dry-run' : 'act',
      replay: true,
      steps: item.steps.map(resolve),
    })
  }
  return (
    <>
      <div className="row between">
        <p>Replay saved steps without using a model.</p>
        <button onClick={() => show('Import')}>
          <Import />
          Import
        </button>
      </div>
      <div className="library panel">
        <div className="catalog">
          {[false, true].map((recipe) => (
            <div key={String(recipe)}>
              <h3 className="row">
                {recipe ? <RotateCcw /> : <Workflow />}
                {recipe ? 'Learned recipes' : 'Workflows'}
              </h3>
              {items.map((it, i) => {
                const Icon = Object.hasOwn(icons, it.app) ? icons[it.app] : Workflow
                return (
                  !!it.recipe === recipe && (
                    <button key={i} aria-pressed={i === index} onClick={() => choose(i)}>
                      <Icon />
                      <div>
                        <strong>{it.name}</strong>
                        <small>
                          {it.app} · {it.count} steps
                        </small>
                      </div>
                    </button>
                  )
                )
              })}
            </div>
          ))}
        </div>
        {!item ? (
          <p className="empty">Import a workflow JSON file to see its steps here.</p>
        ) : (
          <article className="editor">
            <div className="row between">
              <h2>{item.name}</h2>
              <span className="pill green">
                <RotateCcw />
                $0 Replay
              </span>
            </div>
            {item.vars.length > 0 && (
              <div>
                <h3>Variables</h3>
                {item.vars.map((v) => (
                  <label key={v}>
                    <code>{'{{' + v + '}}'}</code>
                    <input
                      placeholder={placeholders.get(v) || v}
                      value={Object.hasOwn(values, v) ? values[v] : ''}
                      onChange={(e) => edit({ ...values, [v]: e.target.value })}
                    />
                  </label>
                ))}
              </div>
            )}
            {!!item.steps.length && (
              <div>
                <h3>Action preview</h3>
                <div className="lines" role="region" aria-label="Action preview" tabIndex={0}>
                  {item.steps.map((step, i) => (
                    <code key={i}>
                      <small>{String(i + 1).padStart(2, '0')}</small>
                      {resolve(step)}
                    </code>
                  ))}
                </div>
              </div>
            )}
            {output && <pre tabIndex={0}>{output}</pre>}
            {!preview && (
              <p>
                {item.recipe
                  ? 'Start the original task in Overview. Replay depends on the current screen.'
                  : 'Desktop execution is unavailable. Generate a Terminal command below.'}
              </p>
            )}
            {missing && <small>Fill in all variables to run these steps.</small>}
            <div className="row wrap">
              <button
                className="icon red"
                title={item.recipe ? 'Delete recipe' : 'Delete workflow'}
                onClick={() => show('Delete')}
              >
                <Trash2 />
              </button>
              {(!item.recipe || preview) && (
                <button
                  onClick={() => (preview ? download(item.name + '.json', item) : show('Export'))}
                >
                  <Download />
                  Export
                </button>
              )}
              <div className="grow" />
              {(preview || !item.recipe) && (
                <>
                  <button disabled={missing || s.active} onClick={() => start(true)}>
                    Dry-Run
                  </button>
                  <button
                    className="primary"
                    disabled={missing || s.active}
                    onClick={() => start(false)}
                  >
                    {preview ? <Play /> : <ArrowUpRight />}
                    {preview ? 'Run ($0)' : 'Show command'}
                  </button>
                </>
              )}
            </div>
          </article>
        )}
      </div>
      {modal && (
        <Dialog
          title={modal + ' ' + (item?.recipe && modal === 'Delete' ? 'recipe' : 'workflow')}
          close={close}
        >
          {modal === 'Delete' ? (
            <p>Delete “{item.name}”? This cannot be undone.</p>
          ) : preview ? (
            <label>
              Choose an exported preview JSON file
              <input
                type="file"
                accept=".json"
                onChange={(e) => {
                  if (e.target.files?.[0]) perform(e.target.files[0])
                  e.target.value = ''
                }}
              />
            </label>
          ) : (
            <label>
              JSON file path
              <input value={path} onChange={(e) => setPath(e.target.value)} />
            </label>
          )}
          {problem && (
            <p role="alert" className="red">
              {problem}
            </p>
          )}
          <div className="row end wrap">
            <button onClick={close}>Cancel</button>
            {(!preview || modal === 'Delete') && (
              <button
                className={modal === 'Delete' ? 'danger' : 'primary'}
                disabled={saving || (modal !== 'Delete' && !path.trim())}
                onClick={() => perform()}
              >
                {modal === 'Delete' ? (item.recipe ? 'Delete recipe' : 'Delete workflow') : modal}
              </button>
            )}
          </div>
        </Dialog>
      )}
    </>
  )
}
