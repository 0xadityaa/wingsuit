import { useState } from 'react'
import { createPortal } from 'react-dom'
import type { Step } from '../lib/session'

export function tone(verdict: string) {
  if (/verified|allow|granted|online/i.test(verdict)) return 'green'
  if (/retry|confirm|approval|paused/i.test(verdict)) return 'amber'
  if (/failed|block|denied|stopped/i.test(verdict)) return 'red'
  if (/dry-run|pointed|guide/i.test(verdict)) return 'purple'
  return 'neutral'
}
export function MicroTileGrid({ steps }: { steps: Step[] }) {
  const [tip, setTip] = useState<{ step: Step; x: number; y: number }>()
  function show(e: HTMLElement, step: Step) {
    const b = e.getBoundingClientRect()
    setTip({
      step,
      x: Math.max(112, Math.min(innerWidth - 112, b.left + 4)),
      y: b.top < 82 ? b.bottom + 84 : b.top,
    })
  }
  return (
    <div className="tiles" onMouseLeave={() => setTip(undefined)} onBlur={() => setTip(undefined)}>
      {Array.from({ length: Math.max(16, steps.length) }, (_, i) => {
        const step = steps[i]
        if (!step) return <i key={i} />
        return (
          <button
            key={i}
            className={tone(step.verdict)}
            aria-label={step.line + ' · ' + step.verdict + ' · ' + step.ms + ' ms'}
            onFocus={(e) => show(e.currentTarget, step)}
            onMouseEnter={(e) => show(e.currentTarget, step)}
            onClick={(e) => show(e.currentTarget, step)}
          />
        )
      })}
      {tip &&
        createPortal(
          <div className="tooltip" role="tooltip" style={{ left: tip.x, top: tip.y }}>
            <code>{tip.step.line}</code>
            <div className="row between">
              <span className={tone(tip.step.verdict)}>{tip.step.verdict}</span>
              {tip.step.ms} ms
            </div>
          </div>,
          document.body,
        )}
    </div>
  )
}
