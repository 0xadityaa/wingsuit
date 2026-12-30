import { useId } from 'react'

export function BrandMark({ size = 32 }: { size?: number }) {
  const id = useId().replace(/[^a-z0-9]/gi, '')
  return (
    <svg role="img" aria-label="Wingsuit" width={size} height={size} viewBox="0 0 512 512">
      <g transform="translate(22 6) scale(5)">
        <defs>
          <linearGradient id={id + 'wing'} x1="80%" y1="0%" x2="34%" y2="94%">
            <stop offset="0" stopColor="#1995ED" />
            <stop offset="0.5" stopColor="#3167F6" />
            <stop offset="1" stopColor="#5853E8" />
          </linearGradient>
          <linearGradient id={id + 'flow'} x1="80%" y1="0%" x2="15%" y2="100%">
            <stop offset="0" stopColor="#089DE0" />
            <stop offset="1" stopColor="#5655EE" />
          </linearGradient>
          <linearGradient id={id + 'dark'} x1="0%" y1="0%" x2="100%" y2="100%">
            <stop offset="0" stopColor="#38BDF8" />
            <stop offset="1" stopColor="#6366F1" />
          </linearGradient>
        </defs>
        <path className="wing" fill={'url(#' + id + 'wing)'} d="M9 43L86 15L59 88L49 55Z" />
        <path className="lightOnly" fill={'url(#' + id + 'flow)'} d="M25 56L42 61L23 80H1Z" />
        <path className="darkOnly" fill={'url(#' + id + 'dark)'} d="M25 56L42 61L23 80H1Z" />
      </g>
    </svg>
  )
}
