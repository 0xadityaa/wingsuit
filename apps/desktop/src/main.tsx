import { createRoot } from 'react-dom/client'
import { X } from 'lucide-react'
import { useSession } from './lib/session'
import { ControlCenter } from './views/ControlCenter'
import { HudView } from './views/HudView'
import { useShortcuts } from './components/Command'
import './style.css'

function App() {
  const s = useSession()
  useShortcuts(s)
  return (
    <>
      {s.hud ? <HudView s={s} /> : <ControlCenter s={s} />}
      {s.error && (
        <div role="alert" className="toast row">
          {s.error}
          <button className="icon" title="Dismiss error" onClick={() => s.fail('')}>
            <X />
          </button>
        </div>
      )}
    </>
  )
}
createRoot(document.getElementById('root')!).render(<App />)
