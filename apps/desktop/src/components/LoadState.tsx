import { useEffect, useState } from 'react'
import { RotateCcw } from 'lucide-react'
import { preview } from '../lib/tauri'

// Preview fixtures are synchronous. Keep native settings read-only until their initial read succeeds.
export function useInitialLoad(name: string, read: () => Promise<void>) {
  const [state, set] = useState<'loading' | 'failed' | 'ready'>(preview ? 'ready' : 'loading')
  async function load() {
    set('loading')
    try {
      await read()
      set('ready')
    } catch {
      set('failed')
    }
  }
  useEffect(() => {
    if (!preview) void load()
  }, [])
  if (state === 'ready') return null
  return state === 'loading' ? (
    <p role="status">Loading {name}…</p>
  ) : (
    <div className="panel item row between">
      <p role="alert">Couldn’t load {name}. Check that Wingsuit is installed and try again.</p>
      <button onClick={load}>
        <RotateCcw />
        Try again
      </button>
    </div>
  )
}
