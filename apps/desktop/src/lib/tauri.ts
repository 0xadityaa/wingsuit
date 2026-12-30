import { downloadDir, join } from '@tauri-apps/api/path'
import { invoke } from '@tauri-apps/api/core'
import { listen } from '@tauri-apps/api/event'
import { mockInvoke, mockListen } from './mockBridge'

export type Tab = 'overview' | 'workflows' | 'models' | 'safety' | 'doctor'
export type Pane = 'accessibility' | 'screen-recording' | 'input-monitoring' | 'microphone'
export type Mode = 'act' | 'guide' | 'dry-run'
export type LaunchMode = Mode | 'point' | 'chat'
export type DaemonStatus = {
  connected: boolean
  url: string
  version: string
  running: boolean
  stopped: boolean
  active_run_id: string
  pid: number | null
  mode: string
}
export type RunStatus = {
  state: string
  run_id: string
  turns: number
  actions: number
  wall_ms: number
  outcome: string
  stopped: boolean
  human_stopped: boolean
}
type CliResult = { ok: boolean; stdout: string; stderr: string; code: number }
export interface Commands {
  daemon_status: [undefined, DaemonStatus]
  daemon_start: [{ cdpPort?: number | null; app?: string | null }, DaemonStatus]
  daemon_stop: [undefined, void]
  run_start: [
    { task: string; mode: Mode; dryRun: boolean; guide: boolean },
    { run_id: string; status: string },
  ]
  run_stop: [{ runId: string }, { ok: boolean; stopped: boolean }]
  run_get: [{ runId: string }, RunStatus]
  approval_reply: [{ approvalId: string; allow: boolean }, { ok: boolean }]
  cli_query: [{ subcommand: string; args: string[] }, CliResult]
  toggle_hud: [undefined, void]
  hide_hud: [undefined, void]
  open_control_center: [undefined, void]
  set_hud_height: [{ height: number }, void]
  open_macos_settings: [{ pane: Pane }, void]
  app_info: [
    undefined,
    { version: string; wingsuit_bin: string | null; binary_exists: boolean; os: string; arch: string },
  ]
}
export type Events = {
  'daemon-event': { seq: number; data: Record<string, unknown> }
  'daemon-status': DaemonStatus
  'shortcut-toggle': Record<string, never>
  navigate: { tab: Tab }
}
export const preview = !('__TAURI_INTERNALS__' in window)
export function call<K extends keyof Commands>(
  cmd: K,
  ...params: Commands[K][0] extends undefined ? [] : [Commands[K][0]]
): Promise<Commands[K][1]> {
  return preview ? (mockInvoke(cmd, params[0]) as Promise<Commands[K][1]>) : invoke(cmd, params[0])
}
export function on<K extends keyof Events>(name: K, handler: (value: Events[K]) => void) {
  return preview
    ? mockListen(name, handler)
    : listen<Events[K]>('wingsuit://' + name, (e) => handler(e.payload))
}
export async function query(subcommand: string, ...args: string[]) {
  const r = await call('cli_query', { subcommand, args })
  if (!r.ok && !(subcommand === 'doctor' && r.stdout.trim().startsWith('{')))
    throw Error(r.stderr || r.stdout || 'Command failed (' + r.code + ')')
  return r.stdout.trim()
}
export function download(name: string, data: unknown) {
  const link = document.createElement('a')
  link.href = URL.createObjectURL(
    new Blob([JSON.stringify(data, null, 2)], { type: 'application/json' }),
  )
  link.download = name
  link.click()
  setTimeout(() => URL.revokeObjectURL(link.href), 10000)
}

export async function exportDoctorReport(checks: { name: string; status: string }[]) {
  if (preview) {
    download('wingsuit-doctor.json', {
      preview,
      checks: checks.map(({ name, status }) => ({ name, status })),
    })
    return ''
  }
  const name = `wingsuit-doctor-${Date.now()}.json`
  const path = await join(await downloadDir(), name)
  await query('doctor', '--json', '--report', path)
  return path
}
