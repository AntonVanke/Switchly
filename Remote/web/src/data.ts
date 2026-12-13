import {useCallback, useEffect, useRef, useState} from 'react'
import {client} from './transport'
import {errorText} from './ui'

export type Phase = 'idle'|'running'|'thinking'|'waiting'|'reconnecting'|'failed'|'paused'
export type TaskTime = {startedAt?:number,durationMs?:number,cachedAt?:number}
export type Thread = TaskTime & {id:string, title:string, project:string, cwd?:string, state:Phase, snippet?:string, updatedAt:number}
export type Question = {id:string, question:string, header?:string, multi?:boolean, options?:{label:string, description?:string}[]}
export type Attachment = {name:string,resource?:string}
export type Item = {
  id:string, kind:'user'|'assistant'|'activity'|'question'|'approval'|'error'|'image', text:string,
  streaming?:boolean, category?:'read'|'command'|'change'|'image', files?:string[],
  attachments?:Attachment[],resource?:string,detailKey?:string,blocks?:Record<string,{language:string,lines:number}>,
  title?:string, detail?:string, src?:string, requestId?:string, answered?:string, questions?:Question[], decisions?:string[]
}
export type History = TaskTime & {
  items:Item[], state:Phase, turnId?:string, cursor?:string, project?:string, revision?:string,
  model?:string, fast?:boolean, depth?:string, canQueue?:boolean, canSteer?:boolean, steerTurnId?:string, queued?:string[]
}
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

export function useQuery<T>(method:string, enabled:boolean, period = 0, cacheMs = 0) {
  const [value, setValue] = useState<T>()
  const [error, setError] = useState('')
  const [busy, setBusy] = useState(false)
  const serial = useRef(0)
  const fetched = useRef(0)
  const run = useCallback(async (name = method, params:Record<string,unknown> = {}) => {
    const seq = ++serial.current
    setBusy(true)
    try {
      const data:T = await client.request(name,params)
      if(seq === serial.current){ setValue(data); fetched.current=Date.now(); setError('') }
      return data
    } catch(e) {
      if(seq === serial.current) setError(errorText(e))
    } finally { if(seq === serial.current) setBusy(false) }
  }, [method])
  useEffect(() => {
    if(!enabled){setBusy(false);return}
    const listener=()=>{if (!document.hidden && Date.now()-fetched.current>=cacheMs) void run()}
    listener()
    document.addEventListener('visibilitychange',listener)
    return () => {document.removeEventListener('visibilitychange',listener); serial.current++}
  }, [enabled, run, cacheMs])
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

type ThreadEvent = TaskTime & {threadId:string, state?:Phase, turnId?:string, item?:Item, resolved?:string, refresh?:boolean}
type Page<T> = (T & {unchanged?:false,revision?:string}) | {unchanged:true,revision:string,state?:Phase,turnId?:string}

function clock(prev:TaskTime,e:ThreadEvent):TaskTime{
  const active=e.state==='waiting'||!!e.state&&running(e.state)
  return {startedAt:e.startedAt??prev.startedAt,
    durationMs:active?undefined:e.durationMs??prev.durationMs}
}

function updateList(rows:Thread[], e:ThreadEvent) {
  return rows.map(t=>t.id===e.threadId ? {
    ...t,...clock(t,e), state:e.state??t.state, snippet:e.item?.questions?.[0]?.question||e.item?.title||e.item?.text?.slice(-128)||t.snippet,
    updatedAt:Date.now()/1000
  }:t)
}
function byTime(a:Thread,b:Thread){return b.updatedAt-a.updatedAt}

export function useThreads(online:boolean) {
  const [rows,setRows]=useState<Thread[]>(()=>client.recent?.threads||[])
  useEffect(()=>client.subscribe(e=>{
    if(e.event==='recent')setRows(prev=>prev.some(t=>!t.cachedAt)?prev:client.recent?.threads||[])
  }),[])
  const [cursor,setCursor]=useState<string>()
  const [error,setError]=useState('')
  const [busy,setBusy]=useState(false)
  const paged=useRef(false)
  const revision=useRef<string|undefined>(undefined)
  const loading=useRef<Map<string,ThreadEvent>|undefined>(undefined)
  const known=useRef(new Set<string>())
  const refresh=useCallback(async(more?:string,check=false)=>{
    if(loading.current||!online)return
    const updates=new Map<string,ThreadEvent>()
    loading.current=updates
    setBusy(true)
    try{
      const page:Page<{threads:Thread[],cursor?:string}>=await client.request('threads',more?{cursor:more}:check?{revision:revision.current}:{})
      if(loading.current!==updates)return
      revision.current=!more&&!updates.size?page.revision:undefined
      if(!page.unchanged){
        if(more)paged.current=true
        if(more||!paged.current)setCursor(page.cursor)
        if(!paged.current)known.current.clear()
        for(const row of page.threads)known.current.add(row.id)
        setRows(prev=>{
          let next=paged.current?merge(prev,page.threads):[...page.threads]
          for(const e of updates.values())next=updateList(next,e)
          return next.sort(byTime)
        })
      }
      setError('')
    }catch(e){if(loading.current===updates)setError(errorText(e))}
    finally{if(loading.current===updates){loading.current=undefined;setBusy(false)}}
  },[online])
  useEffect(()=>{
    if(!online)return
    const poll=()=>{if(!document.hidden)void refresh(undefined,true)}
    void refresh()
    const timer=setInterval(poll,10000)
    let missing:number|undefined
    document.addEventListener('visibilitychange',poll)
    const unsubscribe=client.subscribe(message=>{
      if(message.event!=='thread')return
      const e=message as ThreadEvent
      if(!e.refresh)revision.current=undefined
      loading.current?.set(e.threadId,e)
      if(known.current.has(e.threadId))setRows(prev=>updateList(prev,e).sort(byTime))
      else if(!missing)missing=window.setTimeout(()=>{missing=undefined;poll()},450)
    })
    return ()=>{
      clearInterval(timer);clearTimeout(missing);unsubscribe()
      document.removeEventListener('visibilitychange',poll)
      loading.current=undefined
    }
  },[online,refresh])
  return {rows,cursor,error,busy,refresh}
}

function updateHistory(prev:History,e:ThreadEvent):History {
  const items=e.resolved?prev.items.filter(i=>i.requestId!==e.resolved):prev.items
  return {...prev,...clock(prev,e),revision:e.refresh&&!e.item&&!e.resolved?prev.revision:undefined,items:e.item?merge(items,[e.item]):items,
    state:e.state??prev.state,turnId:e.turnId??(e.refresh?prev.turnId:undefined)}
}

type HistoryPage=Page<History & {baseRevision?:string,order?:string[]}>
function materialize(page:HistoryPage,base?:History):Page<History>|undefined{
  if(page.unchanged)return base?.revision?page:undefined
  const {baseRevision,order,...next}=page
  if(baseRevision===undefined&&order===undefined)return next
  if(!base?.revision||base.revision!==baseRevision||!order||!next.revision)return
  const rows=new Map(base.items.map(item=>[item.id,item]))
  for(const item of next.items)rows.set(item.id,item)
  const items:Item[]=[]
  for(const id of order){
    const row=rows.get(id)
    if(!row)return
    items.push(row)
    rows.delete(id)
  }
  return {...next,items}
}

export class HistoryCache {
  private recent=new Map<string,History>()
  get(id:string){return this.recent.get(id)}
  put(id:string,page:History) {
    this.recent.delete(id)
    const size=page.items.reduce((s,i)=>s+(i.text?.length||0)+(i.src?.length||0)+(i.detail?.length||0),0)
    if(size>1_500_000)return
    if(this.recent.size>=6)this.recent.delete(this.recent.keys().next().value!)
    this.recent.set(id,page)
  }
}

export function useHistory(threadId:string, online:boolean, cache:HistoryCache) {
  const [data,setData]=useState<History|undefined>(()=>cache.get(threadId)??client.recent?.pages[threadId])
  const [error,setError]=useState('')
  const [busy,setBusy]=useState(false)
  const [synced,setSynced]=useState(false)
  const paged=useRef(false)
  const latest=useRef(data)
  useEffect(()=>client.subscribe(e=>{
    if(e.event!=='recent'||latest.current&&!latest.current.cachedAt)return
    latest.current=client.recent?.pages[threadId]
    setData(latest.current)
  }),[threadId])
  const loading=useRef<ThreadEvent[]|undefined>(undefined)
  const refetch=useRef<''|'check'|'full'>('')
  const lastEvent=useRef(0)
  const apply=useCallback((next:History)=>{
    latest.current=next
    setData(next)
    if(!paged.current&&!next.cachedAt)cache.put(threadId,next)
  },[cache,threadId])
  const refresh=useCallback(async(cursor?:string,check=false)=>{
    if(!threadId||!online)return
    if(loading.current){if(!check&&!cursor)refetch.current='full';return}
    const updates:ThreadEvent[]=[]
    loading.current=updates
    setBusy(true)
    try{
      const base=check&&!cursor&&!paged.current?latest.current:undefined
      const reply:HistoryPage=await client.request('thread',{threadId,cursor,revision:base?.revision})
      if(loading.current!==updates)return
      let page=materialize(reply,base)
      if(!page){
        page=materialize(await client.request('thread',{threadId,cursor}))
        if(loading.current!==updates)return
        if(!page)throw new Error('无法同步对话，请重试')
      }
      const prev=latest.current
      if(page.unchanged){
        if(prev&&!updates.length&&page.state&&(prev.state!==page.state||page.turnId!==prev.turnId)){
          apply({...prev,state:page.state,turnId:page.turnId})
        }
      }else if(cursor&&prev){
        paged.current=true
        apply({...prev,cursor:page.cursor,revision:undefined,items:merge(page.items,prev.items)})
      }else{
        let next=page as History
        if(prev&&paged.current){
          const overlap=prev.items.findIndex(i=>i.id===page.items[0]?.id)
          if(overlap>=0)next={...page,cursor:prev.cursor,items:merge(prev.items.slice(0,overlap),page.items)}
          else paged.current=false
        }
        apply(updates.reduce(updateHistory,next))
      }
      setSynced(true)
      setError('')
    }catch(e){if(loading.current===updates)setError(errorText(e))}
    finally{
      if(loading.current===updates){
        loading.current=undefined
        setBusy(false)
        const next=refetch.current
        refetch.current=''
        if(next)void refresh(undefined,next==='check')
      }
    }
  },[online,threadId,apply])
  useEffect(()=>{
    setSynced(false)
    if(!online||!threadId)return
    const poll=()=>{if(!document.hidden)void refresh(undefined,true)}
    void refresh()
    let delayed:number|undefined
    const timer=setInterval(()=>{
      if(Date.now()-lastEvent.current>2000)poll()
    },4000)
    document.addEventListener('visibilitychange',poll)
    const unsubscribe=client.subscribe(message=>{
      if(message.event!=='thread'||message.threadId!==threadId)return
      const e=message as ThreadEvent
      lastEvent.current=Date.now()
      loading.current?.push(e)
      if(latest.current&&!latest.current.cachedAt||e.item)apply(updateHistory(
        latest.current&&!latest.current.cachedAt?latest.current:{items:[],state:e.state||'idle'},e))
      if((e.refresh||!latest.current||!e.item)&&!delayed)delayed=window.setTimeout(()=>{
        delayed=undefined
        if(loading.current&&!refetch.current)refetch.current='check'
        else poll()
      },250)
    })
    return ()=>{
      clearInterval(timer);clearTimeout(delayed);unsubscribe()
      document.removeEventListener('visibilitychange',poll)
      loading.current=undefined;refetch.current=''
    }
  },[online,threadId,refresh,apply])
  return {data,error,busy,synced,refresh}
}
