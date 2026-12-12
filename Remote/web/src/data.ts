import {useCallback, useEffect, useRef, useState} from 'react'
import {client} from './transport'
import {errorText} from './ui'

export type Phase = 'idle'|'running'|'thinking'|'waiting'|'reconnecting'|'failed'|'paused'
export type Thread = {id:string, title:string, project:string, cwd?:string, state:Phase, snippet?:string, updatedAt:number}
export type Question = {id:string, question:string, header?:string, multi?:boolean, options?:{label:string, description?:string}[]}
export type Item = {
  id:string, kind:'user'|'assistant'|'activity'|'question'|'approval'|'error'|'image', text:string,
  title?:string, detail?:string, src?:string, requestId?:string, questions?:Question[], decisions?:string[]
}
export type History = {items:Item[], state:Phase, turnId?:string, cursor?:string}
export type Options = {models:{id:string, name:string, depths:string[], fast:boolean, isDefault?:boolean}[], tools:{id:string, name:string}[]}
export type Unit = '5h'|'7d'|'month'
export type Account = {
  id:number, name:string, plan:string, current:boolean, authorized:boolean, recommended:boolean, expiresAt?:number,
  quotas:Partial<Record<Unit, {remaining:number, resetAt?:number}>>
}
export type Accounts = {accounts:Account[], busy:boolean, progress:string, notice?:string, autoSwitch:boolean, resumeEnabled:boolean, host:string}
export type Usage = {series:{id:number, daily:Record<string,number>}[], loading:boolean, localToday?:number}
export type Draft = {text:string, model?:string, depth?:string, fast?:boolean, tool?:string, files:File[]}

export const running = (s:Phase) => ['running','thinking','reconnecting'].includes(s)

export function useQuery<T>(method:string, enabled:boolean, period = 0) {
  const [value, setValue] = useState<T>()
  const [error, setError] = useState('')
  const [busy, setBusy] = useState(false)
  const serial = useRef(0)
  const run = useCallback(async (name = method, params:Record<string,unknown> = {}) => {
    const seq = ++serial.current
    setBusy(true)
    try {
      const data:T = await client.request(name,params)
      if(seq === serial.current){ setValue(data); setError('') }
      return data
    } catch(e) {
      if(seq === serial.current) setError(errorText(e))
    } finally { if(seq === serial.current) setBusy(false) }
  }, [method])
  useEffect(() => {
    if(!enabled) return
    void run()
    const listener=()=>{if (!document.hidden) void run()}
    document.addEventListener('visibilitychange',listener)
    return () => {document.removeEventListener('visibilitychange',listener); serial.current++}
  }, [enabled, run])
  useEffect(() => {
    if(!enabled || !period || busy) return
    const id = setTimeout(()=>{if (!document.hidden) void run()}, period)
    return () => clearTimeout(id)
  },[period, enabled, busy, run])
  return {value, error, busy, run}
}

function merge<T extends {id:string}>(prior:T[], next:T[]) {
  return Array.from(new Map([...prior, ...next].map(x=>[x.id,x])).values())
}

export function useThreads(online:boolean) {
  const [rows, setRows] = useState<Thread[]>([])
  const [cursor, setCursor] = useState<string>()
  const [error, setError] = useState('')
  const [busy, setBusy] = useState(false)
  const paged = useRef(false)
  const loading = useRef(false)
  const refresh = useCallback(async (more?:string) => {
    if(loading.current || !online) return
    loading.current = true
    setBusy(true)
    try {
      const data:{threads:Thread[],cursor?:string} = await client.request('threads',more ? {cursor:more} : {})
      if(more) paged.current=true
      if(more || !paged.current) setCursor(data.cursor)
      setRows(prev=> (paged.current ? merge(prev,data.threads) : data.threads).sort((a,b)=>b.updatedAt-a.updatedAt))
      setError('')
    } catch(e) { setError(errorText(e)) }
    finally { loading.current=false; setBusy(false) }
  },[online])
  useEffect(()=>{
    if(!online) return
    const poll=()=>{if(!document.hidden)void refresh()}
    poll()
    const id=setInterval(poll,12000)
    document.addEventListener('visibilitychange',poll)
    const unsub=client.subscribe(e=>{
      if(e.event!=='thread') return
      setRows(prev=>prev.map(t=>t.id===e.threadId ? {
        ...t,state:e.state??t.state,snippet:e.item?.title||e.item?.text?.slice(-128)||t.snippet,updatedAt:Date.now()/1000
      }:t).sort((a,b)=>b.updatedAt-a.updatedAt))
    })
    return ()=>{clearInterval(id);unsub();document.removeEventListener('visibilitychange',poll)}
  },[online,refresh])
  return {rows,cursor,error,busy,refresh}
}

export function useHistory(threadId:string, online:boolean) {
  const [data, setData] = useState<History>()
  const [error, setError] = useState('')
  const [busy, setBusy] = useState(false)
  const paged = useRef(false)
  const revision = useRef(0)
  const loading = useRef(false)
  const refresh = useCallback(async (cursor?:string) => {
    if(!threadId || loading.current || !online) return
    const version=revision.current
    loading.current=true
    setBusy(true)
    try {
      const d:History = await client.request('thread',{threadId,cursor})
      if(!cursor && revision.current!==version && dataReceived.current) return
      if(cursor) paged.current=true
      setData(prev=>{
        if(!prev||!paged.current) return d
        if(cursor) return {...prev,cursor:d.cursor,items:merge(d.items,prev.items)}
        const prefix = prev.items.slice(0,Math.max(0,prev.items.findIndex(i=>i.id===d.items[0]?.id)))
        return {...d,cursor:prev.cursor,items:merge(prefix,d.items)}
      })
      dataReceived.current=true
      setError('')
    }catch(e){setError(errorText(e))}
    finally{loading.current=false;setBusy(false)}
  }, [online, threadId])
  const dataReceived = useRef(false)
  useEffect(()=>{
    if(!online || !threadId) return
    const poll=()=>{if(!document.hidden)void refresh()}
    poll()
    const timer=setInterval(poll,7000)
    let delayed:number|undefined
    document.addEventListener('visibilitychange',poll)
    const unsub=client.subscribe(e=>{
      if(e.event!=='thread'||e.threadId!==threadId) return
      revision.current++
      setData(prev=>{
        if(!prev) return prev
        const items=e.resolved ? prev.items.filter(i=>i.requestId!==e.resolved) : prev.items
        return {...prev, items:e.item?merge(items,[e.item]):items,state:e.state??prev.state,turnId:e.turnId??prev.turnId}
      })
      if((!dataReceived.current || !e.item) && !delayed) delayed=window.setTimeout(()=>{delayed=undefined;poll()},500)
    })
    return ()=>{clearInterval(timer);clearTimeout(delayed);unsub();document.removeEventListener('visibilitychange',poll)}
  },[online,threadId,refresh])
  return {data,error,busy,refresh}
}
