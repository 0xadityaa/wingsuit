import { Segments } from './Segments'
import { useEffect, useState } from 'react'
import {
  ArrowRight,
  Pause,
  Play,
  Check,
  MousePointer2,
  RotateCcw,
  ScanLine,
  UserRound,
} from 'lucide-react'

const states = [
  ['Ready', 'Try it', 'Wingsuit finds Save and checks that it’s safe to click.', 'blue'],
  ['Failed', 'Retry', 'The contact didn’t appear. Wingsuit tries Save again.', 'amber'],
  ['Confirmed', 'Reset', 'The contact is in the list. Wingsuit marks the task complete.', 'green'],
]
export function StateInspector() {
  const [index, set] = useState(0)
  const [playing, play] = useState(() => !matchMedia('(prefers-reduced-motion: reduce)').matches)
  useEffect(() => {
    const motion = matchMedia('(prefers-reduced-motion: reduce)')
    const stop = () => {
      if (motion.matches) play(false)
    }
    motion.addEventListener('change', stop)
    return () => motion.removeEventListener('change', stop)
  }, [])
  useEffect(() => {
    if (!playing) return
    const timer = window.setInterval(() => {
      if (!document.hidden && !document.querySelector('.inspector [role=radiogroup]:focus-within'))
        set((i) => (i + 1) % states.length)
    }, 4200)
    return () => clearInterval(timer)
  }, [playing])
  function choose(i: number) {
    play(false)
    set(i)
  }
  const [, action, copy, color] = states[index]
  return (
    <section className="inspector panel">
      <div className={'canvas ' + color} aria-hidden="true">
        <div className="guides" />
        <div className="mini">
          <div className="traffic">
            <i />
            <i />
            <i />
          </div>
          <div className="contact row">
            <div className="avatar">{index === 2 ? <Check /> : <UserRound />}</div>
            <div>
              <strong>{index === 2 ? 'Contact saved' : 'New contact'}</strong>
              <div className="skeleton" />
            </div>
            <span className="save">{index === 2 ? <Check /> : 'Save'}</span>
          </div>
          <div className="pointer">
            <i />
            <MousePointer2 size={32} fill="currentColor" />
            <code>{['Click', 'Retry', 'Saved'][index]}</code>
          </div>
        </div>
      </div>
      <div className="explain">
        <div className="row between">
          <h2 className="row">
            <ScanLine />
            Verification inspector
          </h2>
          <button
            className="demo"
            aria-label={playing ? 'Pause demo' : 'Play demo'}
            onClick={() => play(!playing)}
          >
            {playing ? <Pause /> : <Play />} Demo
          </button>
        </div>
        <Segments
          label="Verification example"
          value={index}
          onChange={choose}
          options={states.map(([label, , , className], value) => ({
            value,
            label,
            className,
            content: (
              <>
                <i className="dot" />
                {label}
              </>
            ),
          }))}
        />
        <div className="row">
          <p aria-live={playing ? 'off' : 'polite'}>{copy}</p>
          <button className="link" onClick={() => choose((index + 1) % 3)}>
            {action}
            {index === 1 ? <RotateCcw /> : <ArrowRight />}
          </button>
        </div>
      </div>
    </section>
  )
}
