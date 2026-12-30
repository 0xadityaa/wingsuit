import { useState } from 'react'
import { ArrowRight, Check, MousePointer2, RotateCcw, ScanLine, UserRound } from 'lucide-react'

const states = [
  ['Ready', 'Act', 'Wingsuit locates the Save button and checks the action before clicking.', 'blue'],
  ['Failed', 'Retry', 'The click changed nothing. Wingsuit rejects “done” and tries again.', 'amber'],
  ['Confirmed', 'Finish', 'The contact appeared in the list. Wingsuit can now accept “done”.', 'green'],
]
export function StateInspector() {
  const [index, set] = useState(0)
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
          <div key={index} className="pointer">
            <i />
            <MousePointer2 size={32} fill="currentColor" />
            <code>{['click 8', 'Δ = 0', 'Δ ≠ 0'][index]}</code>
          </div>
        </div>
      </div>
      <div className="explain">
        <div className="row between">
          <h2 className="row">
            <ScanLine />
            Verification inspector
          </h2>
          <small className="eyebrow">DEMO</small>
        </div>
        <div className="segments">
          {states.map(([name, , , t], i) => (
            <button key={name} className={t} aria-pressed={index === i} onClick={() => set(i)}>
              <i className="dot" />
              {name}
            </button>
          ))}
        </div>
        <div className="row">
          <p aria-live="polite">{copy}</p>
          <button className="link" onClick={() => set((index + 1) % 3)}>
            {action}
            {index === 1 ? <RotateCcw /> : <ArrowRight />}
          </button>
        </div>
      </div>
    </section>
  )
}
