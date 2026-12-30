import { useEffect, useRef, useState } from 'react'
import { createPortal } from 'react-dom'
import type { Step } from '../lib/session'

export function tone(verdict: string) {
  if (/failed|block|denied|stopped|offline/i.test(verdict)) return 'red'
  if (/verified|allow|granted|online/i.test(verdict)) return 'green'
  if (/retry|confirm|approval|paused|connecting/i.test(verdict)) return 'amber'
  if (/dry-run|pointed|guide/i.test(verdict)) return 'purple'
  return 'neutral'
}
export function MicroTileGrid({ steps }: { steps: Step[] }) {
  const grid = useRef<HTMLDivElement>(null)
  const [tip, setTip] = useState<{ x: number; y: number; below: boolean }>()
  const [selected, select] = useState(0)
  const index = Math.min(selected, steps.length - 1)
  const step = steps[index]
  function show(i: number) {
    const tile = grid.current?.children[i]
    if (!tile) return
    const b = tile.getBoundingClientRect()
    const below = b.top < 100
    select(i)
    setTip({
      x: Math.max(120, Math.min(innerWidth - 120, b.left + b.width / 2)),
      y: below ? b.bottom + 8 : b.top - 8,
      below,
    })
  }
  useEffect(() => {
    if (!tip) return
    const close = () => setTip(undefined)
    function scroll(e: Event) {
      if (e.target !== grid.current) close()
    }
    function dismiss(e: KeyboardEvent) {
      if (e.key === 'Escape') {
        e.preventDefault()
        close()
      }
    }
    window.addEventListener('keydown', dismiss, true)
    window.addEventListener('scroll', scroll, true)
    window.addEventListener('resize', close)
    return () => {
      window.removeEventListener('keydown', dismiss, true)
      window.removeEventListener('scroll', scroll, true)
      window.removeEventListener('resize', close)
    }
  }, [!!tip])
  return (
    <div
      className="tiles"
      ref={grid}
      role={step ? 'slider' : undefined}
      tabIndex={step ? 0 : undefined}
      aria-label={step ? 'Run step' : undefined}
      aria-valuemin={step ? 1 : undefined}
      aria-valuemax={steps.length || undefined}
      aria-valuenow={step ? index + 1 : undefined}
      aria-valuetext={step && `Step ${index + 1}, ${step.line}, ${step.verdict}, ${step.ms} ms`}
      onMouseLeave={() => setTip(undefined)}
      onBlur={() => setTip(undefined)}
      onFocus={() => show(index)}
      onKeyDown={(e) => {
        const target: Record<string, number> = {
          ArrowRight: index + 1,
          ArrowLeft: index - 1,
          ArrowUp: index + 1,
          ArrowDown: index - 1,
          Home: 0,
          End: steps.length - 1,
        }
        if (!Object.hasOwn(target, e.key)) return
        e.preventDefault()
        const next = Math.max(0, Math.min(target[e.key], steps.length - 1))
        grid.current?.children[next]?.scrollIntoView({ block: 'nearest' })
        show(next)
      }}
    >
      {Array.from({ length: Math.max(16, steps.length) }, (_, i) => {
        const tile = steps[i]
        if (!tile) return <i key={i} />
        return (
          <i
            key={i}
            className={tone(tile.verdict)}
            data-active={tip && i === index}
            onPointerEnter={() => show(i)}
            onClick={() => show(i)}
          />
        )
      })}
      {tip &&
        step &&
        createPortal(
          <div
            className="tooltip"
            role="tooltip"
            data-below={tip.below}
            style={{ left: tip.x, top: tip.y }}
          >
            <code>{step.line}</code>
            <div className="row between">
              <span className={tone(step.verdict)}>{step.verdict}</span>
              {step.ms} ms
            </div>
          </div>,
          document.body,
        )}
    </div>
  )
}
