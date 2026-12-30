import type { ReactNode } from 'react'

type Option<T> = {
  value: T
  label: string
  title?: string
  content?: ReactNode
  disabled?: boolean
  className?: string
}

export function Segments<T extends string | number>({
  label,
  value,
  options,
  onChange,
  className = '',
}: {
  label: string
  value: T
  options: Option<T>[]
  onChange: (value: T) => void
  className?: string
}) {
  return (
    <div
      className={'segments ' + className}
      role="radiogroup"
      aria-label={label}
      onKeyDown={(e) => {
        const buttons = [...e.currentTarget.querySelectorAll<HTMLButtonElement>('button:enabled')]
        const i = buttons.indexOf(e.target as HTMLButtonElement)
        const rtl = getComputedStyle(e.currentTarget).direction === 'rtl'
        const delta: Record<string, number> = {
          ArrowRight: rtl ? -1 : 1,
          ArrowLeft: rtl ? 1 : -1,
          ArrowDown: 1,
          ArrowUp: -1,
          Home: -i,
          End: buttons.length - 1 - i,
        }
        if (i < 0 || !Object.hasOwn(delta, e.key)) return
        e.preventDefault()
        const next = buttons[(i + delta[e.key] + buttons.length) % buttons.length]
        next.focus()
        next.click()
      }}
    >
      {options.map((o) => (
        <button
          key={o.value}
          type="button"
          role="radio"
          aria-checked={value === o.value}
          tabIndex={value === o.value ? 0 : -1}
          disabled={o.disabled}
          aria-label={o.label}
          title={o.title ?? o.label}
          className={o.className}
          onClick={() => onChange(o.value)}
        >
          {o.content ?? o.label}
        </button>
      ))}
    </div>
  )
}
