import {useCallback, useEffect, useRef, useState} from 'react'
import {joinHistory,insertHistory,joinIndex,settleHistory,settledState} from './history'
import {cachedHistory,client} from './transport'
import {errorText} from './ui'
import type {AnswerDraft} from './questions'

export type Phase = 'idle'|'running'|'thinking'|'waiting'|'reconnecting'|'failed'|'paused'
export type TaskTime = {startedAt?:number,durationMs?:number,cachedAt?:number}
export type Project = {id?:string,name:string,cwd?:string,issue?:string}
export type Thread = TaskTime & {id:string, title:string, project:string, projectId?:string, cwd?:string, state:Phase, modelBusy?:boolean, snippet?:string, updatedAt:number}
export type Question = {id:string, question:string, header?:string, multi?:boolean, options?:{label:string, description?:string}[]}
export type Attachment = {name:string,resource?:string}
export type Item = {
  id:string, kind:'user'|'assistant'|'activity'|'question'|'approval'|'error'|'image', text:string,turnId?:string,clientMessageId?:string,
  streaming?:boolean, category?:'read'|'command'|'change'|'image', files?:string[],imageNames?:Record<string,string>,
  attachments?:Attachment[],resource?:string,detailKey?:string,blocks?:Record<string,{language:string,lines:number}>,
  title?:string, detail?:string, src?:string, requestId?:string, answered?:string, answers?:Record<string,string>, replyTo?:string, questions?:Question[], decisions?:string[]
}
export type History = TaskTime & {
  answerReceipts?:boolean
  items:Item[], partial?:boolean, gaps?:{before:string,cursor:string}[], state:Phase, modelBusy?:boolean, turnId?:string, cursor?:string, project?:string, projectId?:string, cwd?:string, revision?:string,
  model?:string, fast?:boolean, depth?:string, canQueue?:boolean, canSteer?:boolean, steerTurnId?:string, resumeTurnId?:string, queued?:string[]
  lastTurnId?:string,followQueue?:boolean,queueBlocksSend?:boolean,accountBlocked?:boolean,blockedReason?:string,canStop?:boolean,sendReceipts?:boolean,queueItems?:{token:string,text:string,clientMessageId?:string,local?:boolean,attachments?:string[],issue?:string,uncertain?:boolean,canSteer:boolean,canEdit:boolean,canReorder?:boolean,canCancel?:boolean,canStart?:boolean}[]
}
export type Tool = {id:string,name:string,description?:string,category?:'app'|'skill'|'plugin'|'mcp',server?:string,action?:string}
export type DesktopSelection = {model:string,depth?:string,fast?:boolean,source:'composer'|'desktop'|'recent'}
export type Options = {selection?:DesktopSelection,modelSwitch?:boolean,accountBlocked?:boolean,desktopOnly?:boolean,blockedReason?:string,sessionInactive?:boolean,plan?:boolean,models:{id:string, name:string, depths:string[], fast:boolean, isDefault?:boolean}[], tools?:Tool[]}
export type Unit = '5h'|'7d'|'month'
export type Account = {
  id:number, name:string, plan:string, current:boolean, authorized:boolean, authorizationExpired?:boolean, recommended:boolean, expiresAt?:number,
  billingDay?:string, renews?:boolean, billingPending?:boolean, billingStatus?:string, billingMessage?:string,
  displayQuota?:{label:string,remaining:number,resetAt?:number}
  quotas:Partial<Record<Unit, {remaining:number, resetAt?:number}>>
  resetCredits?:{count:number,validUntil:number,nextExpiry?:number}
}
export type Accounts = {
  sessionUsage?:boolean
  accountStatus?:{title:string,kind:string},currentFirst?:boolean
  accounts:Account[], accountActions?:boolean, accountRemoval?:boolean, removalNotice?:string, refreshing?:boolean, busy:boolean, progress:string,
  notice?:string, autoSwitch:boolean, resumeEnabled:boolean, host:string
}
export type Usage = {revision?:string,series:{id:number, daily:Record<string,number>}[], loading:boolean, localToday?:number}
export type Draft = {text:string, outgoing?:import('./sendMode').Outgoing, replies?:Record<string,AnswerDraft&{text:string}>, model?:string, depth?:string, fast?:boolean, tool?:string, toolName?:string, plan?:boolean, files:File[]}

export const running = (s:Phase) => ['running','thinking','reconnecting'].includes(s)

export function useQuery<T>(method:string, enabled:boolean, period = 0, cacheMs = 0, threadId?:string, cwd?:string, projectId?:string) {
  const [value, setValue] = useState<T>()
  const [error, setError] = useState('')
  const [busy, setBusy] = useState(false)
  const serial = useRef(0)
  const fetched = useRef(0)
  const run = useCallback(async (name = method, params:Record<string,unknown> = {}) => {
    const seq = ++serial.current
    setBusy(true)
    try {
      const args=threadId?{...params,threadId}:cwd||projectId?{...params,cwd,projectId}:params
      const data:T = await (name==='models'?client.request('options',{...args,modelsOnly:true},8000):client.request(name,args))
      if(seq === serial.current){ setValue(data); fetched.current=Date.now(); setError('') }
      return data
    } catch(e) {
      if(seq === serial.current) setError(errorText(e))
    } finally { if(seq === serial.current) setBusy(false) }
  }, [method,threadId,cwd,projectId])
  useEffect(()=>{fetched.current=0;setValue(undefined);setError('')},[method,threadId,cwd,projectId])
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
  const accept=(next:T)=>{
    serial.current++
    fetched.current=Date.now()
    setValue(next);setBusy(false);setError('')
  }
  return {value, error, busy, run, accept}
}

function merge<T extends {id:string}>(prior:T[], next:T[]) {
  return Array.from(new Map([...prior, ...next].map(x=>[x.id,x])).values())
}

type ThreadEvent = TaskTime & {threadId:string, queued?:string[], state?:Phase, modelBusy?:boolean, turnId?:string, lastTurnId?:string, item?:Item, resolved?:string, refresh?:boolean}
type Page<T> = (T & {unchanged?:false,revision?:string}) | {unchanged:true,revision:string,state?:Phase,turnId?:string}

function clock(prev:TaskTime,e:ThreadEvent):TaskTime{
  const active=e.state==='waiting'||!!e.state&&running(e.state)
  return {startedAt:e.startedAt??prev.startedAt,
    durationMs:e.durationMs??(active?undefined:prev.durationMs)}
}

function updateList(rows:Thread[], e:ThreadEvent) {
  return rows.map(t=>t.id===e.threadId ? {
    ...t,...clock(t,e), state:settledState(e.state??t.state,e.durationMs),modelBusy:e.state?e.modelBusy:t.modelBusy,
    snippet:e.item?.questions?.[0]?.question||e.item?.title||e.item?.text?.slice(-128)||t.snippet,
    updatedAt:Date.now()/1000
  }:t)
}
function byTime(a:Thread,b:Thread){return b.updatedAt-a.updatedAt}

function useLocalHistory(name:string,value?:Thread[]|History) {
  const local=client.local
  const flush=useRef<()=>void>(()=>{})
  const timer=useRef<number|undefined>(undefined)
  useEffect(()=>{
    const save=()=>{
      clearTimeout(timer.current)
      timer.current=undefined
      flush.current()
      flush.current=()=>{}
    }
    const hidden=()=>{if(document.hidden)save()}
    document.addEventListener('visibilitychange',hidden)
    window.addEventListener('pagehide',save)
    flush.current=()=>{}
    return ()=>{
      save()
      document.removeEventListener('visibilitychange',hidden)
      window.removeEventListener('pagehide',save)
    }
  },[local,name])
  useEffect(()=>{
    if(!name||!value||!local)return
    const savedAt=Date.now()
    flush.current=()=>{
      void local.remember(name,Array.isArray(value)?value:cachedHistory(value,savedAt),savedAt).then(()=>{
        if(Array.isArray(value))client.noteLocalIndex(value,savedAt,local)
      }).catch(()=>{})
    }
    if(timer.current===undefined)timer.current=window.setTimeout(()=>{
      timer.current=undefined
      flush.current()
      flush.current=()=>{}
    },document.hidden?0:450)
  },[local,name,value])
}

function useWarmHistory(rows:Thread[],online:boolean) {
  const local=client.local
  const latest=useRef(rows)
  latest.current=rows
  useEffect(()=>{
    if(!online||!local)return
    let stopped=false,timer:number
    const saved=new Map<string,number>()
    const retryAt=new Map<string,number>()
    async function step(){
      if(stopped||!local)return
      const now=Date.now()
      const row=!document.hidden&&latest.current.slice(0,60).find(t=>
        !t.cachedAt&&now>=(retryAt.get(t.id)??0)&&(saved.get(t.id)??-1)<t.updatedAt)
      if(row){
        saved.set(row.id,row.updatedAt)
        try{
          const previous=await local.recentPage(row.id)
          if(!stopped&&!document.hidden&&(!previous||previous.savedAt<row.updatedAt*1000)){
            const page:History=await client.request('thread',{threadId:row.id,prefetch:true},10000)
            if(!stopped&&page.items?.length){
              const value=cachedHistory({...page,project:row.project,state:row.state},now)
              await local.remember(row.id,value,now,true)
            }
          }
          retryAt.delete(row.id)
        }catch{saved.delete(row.id);retryAt.set(row.id,Date.now()+60000)}
      }
      if(!stopped)timer=window.setTimeout(step,row?1200:10000)
    }
    timer=window.setTimeout(step,1700)
    return ()=>{stopped=true;clearTimeout(timer)}
  },[online,local])
}

export function useThreads(online:boolean,selected?:string) {
  const [rows,setRows]=useState<Thread[]>(()=>joinIndex([],client.recent?.threads||[]))
  const [projects,setProjects]=useState<Project[]>([])
  const [warm,setWarm]=useState(false)
  useWarmHistory(rows,online&&warm&&!selected)
  useLocalHistory('@threads',rows.some(t=>!t.cachedAt)?rows:undefined)
  useEffect(()=>client.subscribe(e=>{
    if(e.event==='recent')setRows(prev=>prev.some(t=>!t.cachedAt)?prev:joinIndex([],client.recent?.threads||[]))
  }),[])
  const [cursor,setCursor]=useState<string>()
  const [error,setError]=useState('')
  const [busy,setBusy]=useState(false)
  const paged=useRef(false)
  const revision=useRef<string|undefined>(undefined)
  const loading=useRef<Map<string,ThreadEvent>|undefined>(undefined)
  const known=useRef(new Set<string>())
  const retry=useRef<number|undefined>(undefined)
  const refresh=useCallback(async(more?:string,check=false)=>{
    if(loading.current||!online)return
    clearTimeout(retry.current)
    const updates=new Map<string,ThreadEvent>()
    loading.current=updates
    setBusy(true)
    try{
      const page:Page<{threads:Thread[],projects?:Project[],cursor?:string,canPrefetch?:boolean}>=await client.request('threads',more?{cursor:more}:check?{revision:revision.current}:{})
      if(loading.current!==updates)return
      revision.current=!more&&!updates.size?page.revision:undefined
      if(!page.unchanged){
        if(!more){setWarm(!!page.canPrefetch);setProjects(page.projects??[])}
        if(more)paged.current=true
        if(more||!paged.current)setCursor(page.cursor)
        if(!paged.current)known.current.clear()
        for(const row of page.threads)known.current.add(row.id)
        setRows(prev=>{
          let next=joinIndex(paged.current||page.cursor||!page.threads.length?prev:[],page.threads)
          for(const e of updates.values())next=updateList(next,e)
          return next.sort(byTime)
        })
      }
      setError('')
    }catch(e){
      if(loading.current!==updates)return
      setError(errorText(e))
      if(!more&&client.desktopOnly)retry.current=window.setTimeout(()=>{if(!document.hidden)void refresh(undefined,true)},2200)
    }
    finally{if(loading.current===updates){loading.current=undefined;setBusy(false)}}
  },[online])
  useEffect(()=>{
    if(!online)return
    if(!client.desktopOnly){setError('请先更新 Mac 上的 Switchly');return}
    const poll=()=>{if(!document.hidden)void refresh(undefined,true)}
    void refresh()
    const background=()=>{if(document.hidden)void refresh(undefined,true)}
    window.addEventListener('switchly:sync',background)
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
      clearInterval(timer);clearTimeout(missing);clearTimeout(retry.current);unsubscribe()
      window.removeEventListener('switchly:sync',background)
      document.removeEventListener('visibilitychange',poll)
      loading.current=undefined;setBusy(false);setError('')
    }
  },[online,refresh])
  return {rows,projects,cursor,error,busy,refresh}
}

function updateHistory(prev:History,e:ThreadEvent):History {
  const items=e.resolved?prev.items.filter(i=>i.requestId!==e.resolved):prev.items
  const changed=e.startedAt!=null&&prev.startedAt!=null&&e.startedAt!==prev.startedAt
  return {...prev,...clock(prev,e),queued:e.queued??prev.queued,revision:e.refresh&&!e.item&&!e.resolved?prev.revision:undefined,items:e.item?merge(items,[e.item]):items,
    state:e.state??prev.state,modelBusy:e.state?e.modelBusy:prev.modelBusy,
    lastTurnId:e.lastTurnId??e.turnId??prev.lastTurnId,
    turnId:e.turnId??(changed?undefined:prev.turnId),steerTurnId:changed?undefined:prev.steerTurnId}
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
  const latest=useRef(data)
  // Only a reply on this connection may enable sending. Cached pages stay read-only.
  const [actions,setActions]=useState<History>()
  const live=useRef<History|undefined>(undefined)
  const checking=useRef<{promise:Promise<History|undefined>,updates:ThreadEvent[]}|undefined>(undefined)
  const publish=useCallback((page?:History)=>{
    live.current=page
    setActions(page)
  },[])
  const syncActions=useCallback(()=>{
    if(!online||!threadId)return Promise.resolve(undefined)
    if(checking.current)return checking.current.promise
    const updates:ThreadEvent[]=[]
    const promise=client.request('threadActions',{threadId},5500).then(reply=>{
      if(checking.current?.updates!==updates||reply?.threadId!==threadId||!reply.state||reply.cachedAt)return live.current
      const next=updates.reduce<History>(updateHistory,{...reply,items:[]})
      publish(settleHistory(next))
      return live.current
    }).catch(()=>live.current).finally(()=>{
      if(checking.current?.updates===updates)checking.current=undefined
    })
    checking.current={promise,updates}
    return promise
  },[threadId,online,publish])
  useLocalHistory(threadId,synced&&!data?.cachedAt?data:undefined)
  const local=client.local
  useEffect(()=>{
    if(!threadId)return
    let live=true
    const restore=(page?:History)=>{
      const prior=latest.current
      if(!live||!page?.cachedAt)return
      if(prior){
        if(!prior.cachedAt||prior.cachedAt>=page.cachedAt)page=joinHistory(page,prior,!!prior.cachedAt)
        else page=joinHistory(prior,page,true)
      }
      latest.current=page
      setData(page)
    }
    void local?.recentPage(threadId).then(entry=>{
      if(entry)restore(cachedHistory(entry.value,entry.savedAt))
    }).catch(()=>{})
    const off=client.subscribe(e=>{if(e.event==='recent')restore(client.recent?.pages[threadId])})
    return ()=>{live=false;off()}
  },[threadId,local])
  const loading=useRef<ThreadEvent[]|undefined>(undefined)
  const refetch=useRef<''|'check'|'full'>('')
  const lastEvent=useRef(0)
  const apply=useCallback((page:History)=>{
    const next=settleHistory(page)
    latest.current=next
    setData(next)
    if(!next.cachedAt)cache.put(threadId,next)
  },[cache,threadId])
  const refresh=useCallback(async(cursor?:string,check=false)=>{
    if(!threadId||!online)return
    if(loading.current){if(!check&&!cursor)refetch.current='full';return}
    const updates:ThreadEvent[]=[]
    loading.current=updates
    setBusy(true)
    try{
      const base=check&&!cursor?latest.current:undefined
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
        apply(insertHistory(prev,page,cursor))
      }else{
        const next=joinHistory(prev,page)
        apply(updates.reduce(updateHistory,next))
      }
      if(!cursor&&latest.current&&!latest.current.cachedAt){
        checking.current=undefined
        publish({...latest.current,items:[]})
        setSynced(true)
      }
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
  },[online,threadId,apply,publish])
  useEffect(()=>{
    setSynced(false)
    publish()
    if(!online||!threadId){setBusy(false);setError('');return}
    const poll=()=>{
      if(document.hidden)return
      const page=live.current
      if(!page||running(page.state)&&!page.turnId&&!page.steerTurnId)void syncActions()
      void refresh(undefined,true)
    }
    void syncActions()
    void refresh()
    let delayed:number|undefined
    const timer=setInterval(()=>{
      if(!live.current||Date.now()-lastEvent.current>2000)poll()
    },4000)
    document.addEventListener('visibilitychange',poll)
    const unsubscribe=client.subscribe(message=>{
      if(message.event!=='thread'||message.threadId!==threadId)return
      const e=message as ThreadEvent
      lastEvent.current=Date.now()
      loading.current?.push(e)
      const status={...e,item:undefined}
      checking.current?.updates.push(status)
      if(live.current)publish(settleHistory(updateHistory(live.current,status)))
      if(latest.current||e.item)apply(updateHistory(latest.current??{items:[],state:e.state||'idle'},e))
      if((e.refresh||!latest.current||!e.item)&&!delayed)delayed=window.setTimeout(()=>{
        delayed=undefined
        if(loading.current&&!refetch.current)refetch.current='check'
        else poll()
      },250)
    })
    return ()=>{
      clearInterval(timer);clearTimeout(delayed);unsubscribe()
      document.removeEventListener('visibilitychange',poll)
      loading.current=undefined;checking.current=undefined;refetch.current=''
    }
  },[online,threadId,refresh,apply,publish,syncActions])
  const backfill=useRef(0)
  const edge=data?.gaps?.at(-1)?.cursor??data?.cursor
  useEffect(()=>{
    if(!online||!synced||busy||error||!edge||backfill.current>=4||document.hidden)return
    const timer=setTimeout(()=>{
      if(document.hidden||loading.current)return
      backfill.current++
      void refresh(edge)
    },2200)
    return ()=>clearTimeout(timer)
  },[online,synced,busy,error,edge,refresh])
  return {data,error,busy,synced,refresh,actions:online?actions:undefined,syncActions}
}
