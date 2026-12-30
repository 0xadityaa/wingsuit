import { useEffect, useState } from 'react'
import { FlaskConical, Monitor, Moon, Sun } from 'lucide-react'
import { preview } from '../lib/tauri'
function syncTheme() {
  const pref = localStorage.getItem('wingsuit-theme') || 'system'
  document.documentElement.dataset.theme =
    pref === 'system' ? (matchMedia('(prefers-color-scheme: light)').matches ? 'light' : 'dark') : pref
}
syncTheme()
matchMedia('(prefers-color-scheme: light)').addEventListener('change', syncTheme)
window.addEventListener('storage', syncTheme)
export function Theme() {
  const [value, set] = useState(localStorage.getItem('wingsuit-theme') || 'system')
  useEffect(() => {
    const change = () => set(localStorage.getItem('wingsuit-theme') || 'system')
    window.addEventListener('storage', change)
    return () => window.removeEventListener('storage', change)
  }, [])
  return (
    <div className="segments theme">
      {[Monitor, Sun, Moon].map((Icon, i) => {
        const name = ['system', 'light', 'dark'][i]
        return (
          <button
            key={name}
            title={name[0].toUpperCase() + name.slice(1)}
            aria-pressed={value === name}
            onClick={() => {
              localStorage.setItem('wingsuit-theme', name)
              set(name)
              syncTheme()
            }}
          >
            <Icon />
          </button>
        )
      })}
    </div>
  )
}
export function Preview() {
  return preview ? (
    <span className="preview row" title="Simulated data. Nothing runs on your Mac.">
      <FlaskConical />
      Preview Mode
    </span>
  ) : null
}
