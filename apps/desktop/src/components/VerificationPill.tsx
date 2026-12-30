import { Check, LoaderCircle, ShieldQuestion } from 'lucide-react'
import { tone } from './MicroTileGrid'
export function VerificationPill({ phase = 'Ready' }: { phase?: string }) {
  return (
    <span
      role="status"
      className={
        'pill ' + (phase === 'Ready' ? 'green' : phase === 'Acting' ? 'blue' : tone(phase))
      }
    >
      {phase === 'Verified' ? (
        <Check />
      ) : phase === 'Awaiting Approval' ? (
        <ShieldQuestion />
      ) : /acting|retrying|connecting/i.test(phase) ? (
        <LoaderCircle className="spinner" />
      ) : (
        <i className="dot" />
      )}
      {phase}
    </span>
  )
}
