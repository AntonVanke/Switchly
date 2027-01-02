import {useEffect,useRef,useState} from 'react'
import {Watch,X} from 'lucide-react'
import {alertHandoff,androidApp} from './Android'
import type {Selection} from './Conversations'
import {client} from './transport'
import {errorText} from './ui'

type Pending={id:string,kind:'thread'|'account',remainingMs:number,localTarget?:Target}
type Target={thread:Selection}|{accountId:number}
type Props={online:boolean,alerts:boolean,openThread:(target:Selection)=>void,openAccount:(id:number,ticket:string)=>void}

export function WatchHandoff({online,alerts,openThread,openAccount}:Props){
  const [pending,setPending]=useState<Pending>()
  const [busy,setBusy]=useState(false)
  const [issue,setIssue]=useState('')
  const [selected,setSelected]=useState('')
  const active=useRef(true)
  const taking=useRef('')
  const notified=useRef('')
  const phone=window as Window&{switchlyHandoff?:string}

  useEffect(()=>{
    active.current=true
    return ()=>{active.current=false}
  },[])
  useEffect(()=>{
    if(!androidApp)return
    const reveal=()=>{
      if(phone.switchlyHandoff){
        setSelected(phone.switchlyHandoff)
        delete phone.switchlyHandoff
      }
    }
    reveal()
    const companion=(event:Event)=>{
      const localTarget=(event as CustomEvent<Target>).detail
      setPending({id:crypto.randomUUID(),kind:'thread' in localTarget?'thread':'account',remainingMs:300000,localTarget})
    }
    window.addEventListener('switchly:s3handoff',companion)
    window.addEventListener('switchly:handoff',reveal)
    return ()=>{
      window.removeEventListener('switchly:handoff',reveal)
      window.removeEventListener('switchly:s3handoff',companion)
    }
  },[])

  useEffect(()=>{
    if(!online){setPending(undefined);return}
    let serial=0
    const sync=async()=>{
      const attempt=++serial
      try{
        const next:Pending=await client.request('handoff.current',{},6000)
        if(attempt!==serial)return
        setPending(old=>old?.localTarget?old:next.id&&next.remainingMs>0?next:undefined)
      }catch{}
    }
    void sync()
    const unsub=client.subscribe(e=>{if(e.event==='handoff')void sync()})
    const visible=()=>{if(!document.hidden)void sync()}
    document.addEventListener('visibilitychange',visible)
    return ()=>{serial++;unsub();document.removeEventListener('visibilitychange',visible)}
  },[online])
  useEffect(()=>{
    if(!pending)return
    setIssue('')
    const timer=setTimeout(()=>setPending(undefined),pending.remainingMs)
    return ()=>clearTimeout(timer)
  },[pending])
  useEffect(()=>{
    if(!alerts)return
    if(notified.current&&notified.current!==pending?.id){
      alertHandoff(notified.current,'clear')
      notified.current=''
    }
    if(pending&&!notified.current&&document.hidden){
      alertHandoff(pending.id,pending.kind)
      notified.current=pending.id
    }
  },[alerts,pending])

  const take=async(dismiss=false)=>{
    if(!pending||taking.current||!online)return
    const id=pending.id
    taking.current=id
    setBusy(true);setIssue('')
    try{
      const target:Target=pending.localTarget??await client.request('handoff.consume',{id,dismiss},8000)
      if(!active.current)return
      setPending(p=>p?.id===id?undefined:p)
      if(dismiss)return
      if('thread' in target)openThread(target.thread)
      else openAccount(target.accountId,id)
    }catch(error){
      if(active.current)setIssue(errorText(error))
    }finally{
      taking.current=''
      if(active.current)setBusy(false)
    }
  }
  useEffect(()=>{
    if(selected&&selected===pending?.id&&online&&!busy){
      setSelected('')
      void take()
    }
  },[selected,pending?.id,online,busy])
  if(!pending&&!issue)return null
  return <div className="watchHandoff row" role="status">
    <Watch aria-hidden="true"/>
    <span className="grow">{issue||(pending?.kind==='thread'?'手表请求打开对话':'手表请求切换账号')}</span>
    {pending&&<button className="link" disabled={busy||!online} onClick={()=>void take()}>{busy?'处理中…':'打开'}</button>}
    <button className="ic" aria-label="忽略手表请求" disabled={busy} onClick={()=>pending?void take(true):setIssue('')}><X/></button>
  </div>
}
