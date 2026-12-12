import {useEffect, useId, useRef, type ReactNode} from 'react'
import {Check, ChevronRight, X, type LucideIcon} from 'lucide-react'

export function Sheet({title, close, children}: {title: string, close: () => void, children: ReactNode}) {
  const dialog = useRef<HTMLDialogElement>(null)
  const id = useId()
  useEffect(() => {
    const el = dialog.current!
    el.showModal()
    return () => el.close()
  }, [])
  return <dialog className="sheet" ref={dialog} aria-labelledby={id} onCancel={close}
    onClick={e => { if (e.target === dialog.current && e.clientY < dialog.current.getBoundingClientRect().top) close() }}>
    <div className="handle" />
    <div className="panelTitle"><span className="txt" id={id}>{title}</span>
      <IconButton icon={X} label="关闭" onClick={close} />
    </div>
    {children}
  </dialog>
}

type ButtonProps = {icon: LucideIcon, onClick: () => void, disabled?: boolean}
export function IconButton({icon: Icon, label, onClick, kind = 'round', disabled}: ButtonProps & {label: string, kind?: string}) {
  return <button className={'ic ' + kind} onClick={onClick} aria-label={label} disabled={disabled}><Icon /></button>
}

export function Row({icon: Icon, onClick, title, desc, checked, disabled}: ButtonProps & {title: string, desc?: string, checked?: boolean}) {
  return <button className="cardrow" onClick={onClick} disabled={disabled} aria-pressed={checked}>
    <Icon /><span className="grow">{title}{desc && <span className="subtitle">{desc}</span>}</span>
    {checked === undefined ? <ChevronRight /> : checked && <Check className="plus" />}
  </button>
}

export function Segments({options, current, select, inset}: {options: ReactNode[], current: number, select: (i: number) => void, inset?: boolean}) {
  return <div className={inset ? 'seg inset' : 'seg'}>{options.map((name, i) =>
    <button key={i} className={current === i ? 'sel' : ''} aria-pressed={current === i} onClick={() => select(i)}>{name}</button>
  )}</div>
}

export function errorText(e: unknown) {
  return e instanceof Error ? e.message : '未能完成操作'
}

export function Problem({message, retry}: {message: string, retry?: () => void}) {
  return <div role="alert" className="notice"><span className="grow">{message}</span>
    {retry && <button className="link" onClick={retry}>重试</button>}</div>
}

export function shortTime(unix: number) {
  const d = new Date(unix * 1000)
  return d.toDateString() === new Date().toDateString()
    ? d.toLocaleTimeString('zh-CN', {hour: '2-digit', minute: '2-digit', hour12: false})
    : (d.getMonth() + 1) + '/' + d.getDate()
}
