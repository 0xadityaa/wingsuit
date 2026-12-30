import { useLayoutEffect, useRef, type ReactNode } from 'react'
import { X } from 'lucide-react'
export function Dialog({
  title,
  close,
  children,
  drawer = false,
}: {
  title: string
  close: () => void
  drawer?: boolean
  children: ReactNode
}) {
  const ref = useRef<HTMLDialogElement>(null)
  useLayoutEffect(() => {
    const el = ref.current!
    el.showModal()
    return () => el.close()
  }, [])
  return (
    <dialog
      ref={ref}
      aria-label={title}
      onCancel={close}
      className={drawer ? 'drawer' : undefined}
      onClick={(e) => {
        if (drawer && e.target === e.currentTarget) close()
      }}
    >
      {!drawer && (
        <div className="row between">
          <h2>{title}</h2>
          <button className="icon" title="Close" onClick={close}>
            <X />
          </button>
        </div>
      )}
      {children}
    </dialog>
  )
}
