import { useEffect, useState } from 'react'
import { FlaskConical, Monitor, Moon, Sun } from 'lucide-react'
import { preview } from '../lib/tauri'
import { Segments } from './Segments'

function syncTheme() {
  const pref = localStorage.getItem('wingsuit-theme') || 'system'
  const root = document.documentElement
  root.classList.add('switching')
  root.dataset.theme =
    pref === 'system'
      ? matchMedia('(prefers-color-scheme: light)').matches
        ? 'light'
        : 'dark'
      : pref
  void root.offsetWidth
  requestAnimationFrame(() => root.classList.remove('switching'))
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
    <Segments
      label="Appearance"
      className="theme"
      value={value}
      options={[Monitor, Sun, Moon].map((Icon, i) => ({
        value: ['system', 'light', 'dark'][i],
        label: ['System', 'Light', 'Dark'][i],
        content: <Icon />,
      }))}
      onChange={(name) => {
        localStorage.setItem('wingsuit-theme', name)
        set(name)
        syncTheme()
      }}
    />
  )
}
export function Preview() {
  return preview ? (
    <span className="preview row" title="Simulated data. Nothing runs on your Mac.">
      <FlaskConical />
      Preview mode
    </span>
  ) : null
}
