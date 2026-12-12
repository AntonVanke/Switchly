import {useEffect,useRef,useState} from 'react'
import {createRoot} from 'react-dom/client'
import {ArrowLeftRight,ChartNoAxesColumn,ChevronDown,CloudOff,Folder,MessagesSquare,Monitor,Moon,RefreshCw,Settings2,Unlink,Wifi} from 'lucide-react'
import {client} from './transport'
import {type Accounts, type Draft, useQuery,useThreads} from './data'
import {Problem,Row,Sheet,errorText} from './ui'
import {Conversations,newSelection,type Selection} from './Conversations'
import {Chat} from './Chat'
import {Avatar,AccountPage,UsagePage} from './Accounts'
import './mobile.css'

type Status=typeof client.status
const connection={unpaired:'未配对',connecting:'正在连接',waiting:'等待 Mac 上线',offline:'正在重连',duplicate:'另一台手机或页面已连接',error:'连接失败',online:'已连接'}
const tabs=[['对话',MessagesSquare],['账号',ArrowLeftRight],['用量',ChartNoAxesColumn],['设置',Settings2]] as const

function Pair(){
  const [value,setValue]=useState('')
  const [error,setError]=useState('')
  const [busy,setBusy]=useState(false)
  const submit=async()=>{
    setBusy(true);setError('')
    try{await client.pair(value)}
    catch(e){setError(errorText(e))}
    finally{setBusy(false)}
  }
  return <main className="pair">
    <img width="80" height="80" src="/icon-192.png" alt="" />
    <h1 className="pageTitle">Switchly Remote</h1>
    <p className="blurb">用手机相机扫描 Mac 上 Switchly 显示的二维码，或粘贴配对链接。</p>
    <form onSubmit={e=>{e.preventDefault();void submit()}} className="stack">
      <input type="password" autoComplete="off" autoCorrect="off" autoCapitalize="none" spellCheck={false} placeholder="配对链接" aria-label="配对链接" className="field" value={value} onChange={e=>setValue(e.target.value)}/>
      {error&&<Problem message={error}/>}
      <button className="primary" disabled={!value.trim()||busy}>连接 Mac</button>
    </form>
  </main>
}

function Workspace({status}:{status:Status}){
  const online=status==='online'
  const [tab,setTab]=useState(0)
  const [show,setShow]=useState<''|'device'|'confirm'|'new'>('')
  const [target,setTarget]=useState<Selection>()
  const [scope,setScope]=useState<number>()
  const [drafts,setDrafts]=useState<Record<string,Draft>>({})
  const [dark,setDark]=useState(()=>matchMedia('(prefers-color-scheme:dark)').matches)
  const [issue,setIssue]=useState('')
  const draftsKey=target?.id||'new:'+(target?.cwd||'')
  const users=useQuery<Accounts>('accounts',online,tab===1?10000:60000)
  const threads=useThreads(online)
  const account=users.value?.accounts.find(a=>a.current)
  const remaining=account?.quotas['7d']?.remaining
  const host=users.value?.host||'Mac'
  const go=(page:number)=>{setShow('');setTarget(undefined);setTab(page);setScope(undefined)}
  const open=(s:Selection)=>{
    if(!target)history.pushState({chat:true},'')
    setShow('');setTarget(s)
  }
  useEffect(()=>{
    const pop=()=>{setShow('');setTarget(undefined)}
    window.addEventListener('popstate',pop)
    return ()=>window.removeEventListener('popstate',pop)
  },[])
  const busyRef=useRef(users.busy)
  busyRef.current=users.busy
  useEffect(()=>{
    let timer:number
    const schedule=()=>{clearTimeout(timer);timer=window.setTimeout(()=>busyRef.current?schedule():void users.run(),400)}
    const unsub=client.subscribe(e=>{if(e.event==='accounts'&&online)schedule()})
    return ()=>{clearTimeout(timer);unsub()}
  },[online,users.run])
  const close=()=>setShow('')
  const device=()=>setShow('device')
  const projects=Array.from(new Map(threads.rows.filter(t=>t.project&&t.cwd).map(t=>[t.cwd!,t.project])).entries())
  return <main className="base">
    {!target&&<div className="spread top">
      <button className="device" onClick={device}><span className="machine"><Monitor/><span className={online?'light':'light warn'}/></span><span className="txt">{host}</span><span className="down"><ChevronDown/></span></button>
      {account&&<button className="quick" aria-label={'切换账号 '+account.name} onClick={()=>go(1)}><Avatar a={account}/>{remaining===undefined?'-':remaining+'%'}<ArrowLeftRight/></button>}
    </div>}
    {!online&&<button className="notice" onClick={device}><CloudOff/>{connection[status]}</button>}
    {target?<Chat key={draftsKey} target={target} online={online} back={()=>{history.back()}} open={open} refresh={()=>void threads.refresh()}
      draft={drafts[draftsKey]||{text:'',files:[]}} change={d=>setDrafts(prev=>({...prev,[draftsKey]:d}))}/>
      : <>
        {tab===0&&<Conversations list={threads} open={open} create={()=>setShow('new')} online={online}/>}
        {tab===1&&<AccountPage users={users} online={online} showStats={id=>{setScope(id);setTab(2)}}/>}
        {tab===2&&<UsagePage users={users} online={online} initial={scope}/>}
        {tab===3&&<>
          <div className="heading"><h1 className="pageTitle">设置</h1></div>
          <div className="scroll pad settings">
            <h2 className="sub">设备</h2><Row icon={Monitor} title={host} desc={connection[status]} onClick={device}/>
            <h2 className="sub">账号</h2>
            <Row icon={ArrowLeftRight} title="额度耗尽后切换并继续" desc="仅在执行中的任务因额度中断时" checked={users.value?.autoSwitch??false} disabled={!online||!users.value||users.busy}
              onClick={()=>users.run('settings',{autoSwitch:!users.value?.autoSwitch})}/>
            {users.error&&<Problem message={users.error} retry={()=>void users.run()}/>}
            <h2 className="sub">显示</h2>
            <Row icon={Moon} title="深色模式" checked={dark} onClick={()=>{
              document.documentElement.style.colorScheme=dark?'light':'dark'
              setDark(!dark)
            }}/>
            <h2 className="sub">配对</h2>
            <Row icon={Unlink} title="解除配对" onClick={()=>setShow('confirm')}/>
          </div>
        </>}
        <nav className="tabs">{tabs.map(([name,Icon],i)=><button key={name} onClick={()=>go(i)} className={tab===i?'sel':''} aria-current={tab===i?'page':undefined}>
          <Icon/>{name}
        </button>)}</nav>
      </>
    }
    {show==='device'&&<Sheet title="设备与连接" close={close}>
      <div className="step"><Wifi/>云端中继<span className="grow"/>{location.hostname}</div>
      <div className="step"><Monitor/><span className="txt">{host}</span><span className="grow"/>{connection[status]}</div>
      {!online&&<Row icon={RefreshCw} title="重新连接" onClick={()=>{close();void client.connect()}}/>}
      <Row icon={Unlink} title="解除配对" onClick={()=>setShow('confirm')}/>
    </Sheet>}
    {show==='confirm'&&<Sheet title="解除配对？" close={close}>
      <p className="blurb">此设备将清除配对信息和未发送的草稿。再次连接需重新扫码。</p>
      {issue&&<Problem message={issue}/>}
      <div className="cta"><button className="secondary" onClick={close}>取消</button>
        <button className="danger" onClick={()=>client.unpair().catch(e=>setIssue(errorText(e)))}>解除配对</button></div>
    </Sheet>}
    {show==='new'&&<Sheet title="新建对话" close={close}>
      <Row icon={MessagesSquare} title="未归入项目" onClick={()=>open(newSelection())}/>
      {projects.map(([cwd,name])=><Row key={cwd} icon={Folder} title={name} onClick={()=>open(newSelection(name,cwd))}/>)}
    </Sheet>}
  </main>
}

function App(){
  const [status,setStatus]=useState<Status>()
  useEffect(()=>{
    const viewport=window.visualViewport
    if(!viewport)return
    const root=document.getElementById('root')!
    function adjust(){
      if(!viewport || viewport.scale!==1)return
      root.style.height=viewport.height+'px'
      root.style.top=viewport.offsetTop+'px'
    }
    adjust()
    viewport.addEventListener('resize',adjust)
    viewport.addEventListener('scroll',adjust)
    return ()=>{
      viewport.removeEventListener('resize',adjust)
      viewport.removeEventListener('scroll',adjust)
    }
  },[])
  useEffect(()=>{
    const unsubscribe=client.subscribe(e=>{if(e.event==='connection')setStatus(client.status)})
    void client.connect()
    const reconnect=()=>{if(!document.hidden && client.status==='offline')void client.connect()}
    document.addEventListener('visibilitychange',reconnect)
    window.addEventListener('online',reconnect)
    return ()=>{
      unsubscribe();client.disconnect()
      document.removeEventListener('visibilitychange',reconnect)
      window.removeEventListener('online',reconnect)
    }
  },[])
  if(!status)return <div className="empty">正在连接…</div>
  return status==='unpaired'||status==='error'?<Pair/>:<Workspace status={status}/>
}
createRoot(document.getElementById('root')!).render(<App/>)
