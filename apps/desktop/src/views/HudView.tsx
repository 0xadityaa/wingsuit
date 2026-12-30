import { useEffect, useLayoutEffect, useRef, useState } from 'react'
import { Preview, Theme } from '../components/Appearance'
import { Command, LiveRun } from '../components/Command'
import { VerificationPill } from '../components/VerificationPill'
import { call, preview } from '../lib/tauri'
import type { Session } from '../lib/session'
export function HudView({ s }: { s: Session }) {
  const ref = useRef<HTMLDivElement>(null)
  const content = useRef<HTMLDivElement>(null)
  const [height, setHeight] = useState<number>()
  useLayoutEffect(() => {
    document.title = 'Wingsuit command bar'
    const observer = new ResizeObserver(([entry]) => setHeight(Math.ceil(entry.contentRect.height)))
    observer.observe(content.current!)
    return () => observer.disconnect()
  }, [])
  useEffect(() => {
    if (preview) return
    const observer = new ResizeObserver(() => {
      if (ref.current)
        call('set_hud_height', {
          height: Math.ceil(ref.current.getBoundingClientRect().height) + 16,
        }).catch(s.fail)
    })
    observer.observe(ref.current!)
    return () => observer.disconnect()
  }, [])
  return (
    <main className={preview ? 'hud backdrop' : 'hud'}>
      <div className="glass" ref={ref}>
        <Command s={s} />
        <div className="expansion" style={{ height }}>
          <div ref={content}>
            <LiveRun s={s} />
          </div>
        </div>
        <div className="row foot" data-tauri-drag-region="">
          <VerificationPill phase={s.run?.phase ?? s.connection} />
          <div className="grow" data-tauri-drag-region="" />
          <Preview />
          <Theme />
        </div>
      </div>
    </main>
  )
}
