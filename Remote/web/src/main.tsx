import {useEffect,useLayoutEffect,useRef,useState} from 'react'
import {createRoot} from 'react-dom/client'
import {androidApp,installed,checkForUpdates,UpdateSheet,WatchInstall,useAndroidUpdate,useTaskAlerts} from "./Android"
import {ArrowLeftRight,Bell,Camera,Download,ChartNoAxesColumn,ChevronDown,CloudOff,ImageMinus,MessagesSquare,Monitor,Moon,SquarePen,RefreshCw,ScanLine,Settings2,Sun,Unlink,Watch,Wifi} from 'lucide-react'
import {client} from './transport'
import {type Accounts, type Draft, HistoryCache,useQuery,useThreads} from './data'
import type {SendMode} from './sendMode'
import {Problem,Row,Sheet,Segments,errorText} from './ui'
import {NewChat} from './NewChat'
import {editorKey} from './storage'
import {Conversations,type Selection} from './Conversations'
import {Chat} from './Chat'
import {Avatar,AccountPage} from './Accounts'
import {Dashboard} from './Dashboard'
import {WatchHandoff} from './WatchHandoff'
import {Digits} from './Numbers'
import {reducedMotion,transitionTheme} from './motion'
import './mobile.css'
import './motion.css'
import './fold.css'

type Status=typeof client.status
const connection={unpaired:'未配对',connecting:'正在连接',waiting:'等待 Mac 上线',offline:'正在重连',duplicate:'另一台手机或页面已连接',error:'连接失败',online:'已连接'}
const tabs=[['对话',MessagesSquare],['账号',ArrowLeftRight],['仪表盘',ChartNoAxesColumn],['设置',Settings2]] as const
const agent=navigator.userAgent
const themeKey='switchly.theme'
const largeScreen=matchMedia('(min-width: 680px), (horizontal-viewport-segments: 2)')
const sidebarKey='switchly.sidebar'
const systemDark=matchMedia('(prefers-color-scheme:dark)')

function useTheme(){
  const [preference,setPreference]=useState(()=>localStorage.getItem(themeKey))
  const [system,setSystem]=useState(systemDark.matches)
  const dark=preference?preference==='dark':system
  useEffect(()=>{
    const update=()=>setSystem(systemDark.matches)
    systemDark.addEventListener('change',update)
    return ()=>systemDark.removeEventListener('change',update)
  },[])
  useLayoutEffect(()=>{
    const root=document.documentElement
    root.dataset.theme=dark?'dark':'light'
    const color=getComputedStyle(root).getPropertyValue('--paper').trim()
    document.querySelectorAll<HTMLMetaElement>('meta[name="theme-color"]').forEach(meta=>{meta.content=color})
    if(androidApp&&preference)location.assign('switchly://theme/'+root.dataset.theme)
  },[dark,preference])
  const toggleTheme=()=>{
    const theme=dark?'light':'dark'
    transitionTheme()
    setPreference(theme)
    localStorage.setItem(themeKey,theme)
  }
  return {dark,toggleTheme}
}

function deviceName(){
  if(androidApp)return 'Android · Switchly'
  const os=/Android/.test(agent)?'Android':/iPhone/.test(agent)?'iPhone':/iPad/.test(agent)||navigator.maxTouchPoints>1&&/Macintosh/.test(agent)?'iPad':
    /Macintosh/.test(agent)?'Mac':/Windows/.test(agent)?'Windows':/Linux/.test(agent)?'Linux':''
  const browser=/Edg/.test(agent)?'Edge':/Firefox|FxiOS/.test(agent)?'Firefox':/Chrome|CriOS/.test(agent)?'Chrome':/Safari/.test(agent)?'Safari':'浏览器'
  return [os,browser].filter(Boolean).join(' · ')
}

function Pair(){
  const {latest}=useAndroidUpdate()
  const [value,setValue]=useState('')
  const [error,setError]=useState('')
  const [busy,setBusy]=useState(false)
  const submit=async()=>{
    setBusy(true);setError('')
    try{
      if(androidApp){
        const link=value.trim()
        if(!/^https:\/\/[a-z0-9.-]+(?::[0-9]{1,5})?\/#pair=[a-f0-9]{64}$/i.test(link))throw new Error('请粘贴 Mac 上的完整配对链接')
        location.assign('switchly://pair#'+encodeURIComponent(link))
      }else await client.pair(value)
    }
    catch(e){setError(errorText(e))}
    finally{setBusy(false)}
  }
  return <main className="pair">
    <img width="80" height="80" src="/icon-192.png" alt="" />
    <h1 className="pageTitle">Switchly Remote</h1>
    {androidApp?<a className="link scan" href="switchly://pair"><ScanLine/>扫码配对</a>:
      <p className="blurb">用手机相机扫描 Mac 上 Switchly 显示的二维码，或粘贴配对链接。</p>}
    <form onSubmit={e=>{e.preventDefault();void submit()}} className="stack">
      <input type="password" autoComplete="off" autoCorrect="off" autoCapitalize="none" spellCheck={false} placeholder="配对链接" aria-label="配对链接" className="field" value={value} onChange={e=>setValue(e.target.value)}/>
      {error&&<Problem message={error}/>}
      <button className="primary" disabled={!value.trim()||busy}>连接 Mac</button>
    </form>
    {androidApp&&<WatchInstall/>}
    {androidApp&&<button className="link scan" onClick={checkForUpdates}>
      <Download/>{latest?'更新到 '+latest:'检查更新'}{!latest&&installed&&<span className="tiny muted">v{installed}</span>}
    </button>}
  </main>
}

function Relink({link,close}:{link:string,close:()=>void}){
  const [value,setValue]=useState(link)
  const [error,setError]=useState('')
  const [busy,setBusy]=useState(false)
  const attempt=useRef<AbortController|undefined>(undefined)
  useEffect(()=>()=>attempt.current?.abort(),[])
  const submit=async()=>{
    const controller=new AbortController()
    attempt.current=controller
    setBusy(true);setError('')
    try{await client.relink(value,controller.signal);close()}
    catch(e){if(!controller.signal.aborted)setError(errorText(e))}
    finally{setBusy(false)}
  }
  return <Sheet title="重新配对" close={close}>
    <p className="blurb">请在原 Mac 的「手机控制」中为这台手机选择「重新配对」。确认后保留本机草稿和缓存。</p>
    {androidApp&&<Row icon={ScanLine} title="扫描重新配对码" disabled={busy} onClick={()=>location.assign('switchly://relink')}/>}
    <form onSubmit={e=>{e.preventDefault();void submit()}} className="stack">
      <input type="password" autoComplete="off" autoCorrect="off" autoCapitalize="none" spellCheck={false}
        placeholder="粘贴重新配对链接" aria-label="重新配对链接" className="field" value={value} disabled={busy}
        onChange={e=>setValue(e.target.value)}/>
      {error&&<Problem message={error}/>}
      <button className="primary" disabled={!value.trim()||busy}>{busy?'正在验证 Mac…':'确认重新配对'}</button>
    </form>
  </Sheet>
}

function Workspace({status,dark,toggleTheme,relink}:{status:Status,relink:()=>void}&ReturnType<typeof useTheme>){
  const online=status==='online'
  const [disconnected,setDisconnected]=useState(false)
  useEffect(()=>{
    if(online){setDisconnected(false);return}
    const timer=setTimeout(()=>setDisconnected(true),2600)
    return ()=>clearTimeout(timer)
  },[online])
  const {latest,alerts,s3}=useAndroidUpdate()
  const [tab,setTab]=useState(0)
  const [watchAccount,setWatchAccount]=useState<{id:number,ticket:string}>()
  const [show,setShow]=useState<''|'device'|'confirm'|'new'>('')
  const [wide,setWide]=useState(largeScreen.matches)
  const [sidebar,setSidebar]=useState(()=>localStorage.getItem(sidebarKey)!=='closed')
  useEffect(()=>{
    const resize=()=>setWide(largeScreen.matches)
    largeScreen.addEventListener('change',resize)
    return ()=>largeScreen.removeEventListener('change',resize)
  },[])
  const toggleSidebar=()=>{localStorage.setItem(sidebarKey,sidebar?'closed':'open');setSidebar(!sidebar)}
  const [target,setTarget]=useState<Selection>()
  const split=wide&&tab===0
  const [leaving,setLeaving]=useState(false)
  const [scope,setScope]=useState<number>()
  const local=client.local
  const [drafts]=useState(()=>new Map<string,Draft>())
  const [,redraw]=useState(0)
  const [draftIssues]=useState(()=>new Map<string,string>())
  const [mode,setMode]=useState<SendMode>(()=>localStorage.getItem('switchly:sendMode')==='steer'?'steer':'follow')
  const [imageStatus,setImageStatus]=useState('')
  const [cache]=useState(()=>new HistoryCache())
  const [cachedAt,setCachedAt]=useState(client.recent?.savedAt)
  useEffect(()=>client.subscribe(e=>{if(e.event==='recent')setCachedAt(client.recent?.savedAt)}),[])
  const [issue,setIssue]=useState('')
  const [unlinking,setUnlinking]=useState(false)
  const draftsKey=editorKey(target)
  const editing=!!target
  const navigated=useRef(false)
  useEffect(()=>{
    let mounted=true
    void local?.lastEditor().then(last=>{
      if(!last||!mounted||navigated.current)return
      drafts.set(last.name,last.draft)
      if(!history.state?.chat)history.pushState({chat:true},'')
      setTarget(last.target)
    }).catch(()=>{})
    return ()=>{mounted=false}
  },[local,drafts])
  useEffect(()=>{
    if(!editing||drafts.has(draftsKey))return
    let current=true
    async function load(){
      let value:Draft|undefined
      try{
        value=await local?.draft(draftsKey)
        if(!value&&local&&target?.projectId&&!target.id&&target.cwd){
          const previous=editorKey({id:'',cwd:target.cwd})
          const legacy=await local.draft(previous)
          if(legacy&&current&&!drafts.has(draftsKey)){
            await local.save(draftsKey,legacy)
            await local.save(previous,{text:'',files:[]})
            value=legacy
          }
        }
      }
      catch{if(current)draftIssues.set(draftsKey,'未能读取本机草稿')}
      if(current&&!drafts.has(draftsKey)){
        drafts.set(draftsKey,value??{text:'',files:[]})
        redraw(n=>n+1)
      }
    }
    void load()
    return ()=>{current=false}
  },[editing,draftsKey,drafts,local,draftIssues])
  const saveDraft=(key:string,draft:Draft)=>{
    drafts.set(key,draft)
    const notify=(issue:string)=>{
      if(drafts.get(key)!==draft||issue===(draftIssues.get(key)||''))return
      if(issue)draftIssues.set(key,issue)
      else draftIssues.delete(key)
      redraw(n=>n+1)
    }
    void local?.save(key,draft).then(()=>notify(''),()=>notify('草稿保存失败'))
  }
  const changeDraft=(update:Draft|((draft:Draft)=>Draft),expected?:Draft,created?:string)=>{
    const prior=drafts.get(draftsKey)!
    if(expected&&prior!==expected)return false
    const next=typeof update==='function'?update(prior):update
    if(next===prior)return false
    if(created&&!drafts.has(created)){
      saveDraft(created,next)
      saveDraft(draftsKey,{text:'',files:[]})
    }else saveDraft(draftsKey,next)
    redraw(n=>n+1)
    return true
  }
  const clearImages=async()=>{
    try{await local?.clearImages();setImageStatus('已清理')}
    catch{setImageStatus('清理失败')}
  }
  useEffect(()=>{
    if(!imageStatus)return
    const timer=setTimeout(()=>setImageStatus(''),2200)
    return ()=>clearTimeout(timer)
  },[imageStatus])
  const users=useQuery<Accounts>('accounts',online,tab===1||tab===2?10000:60000)
  const threads=useThreads(online,target?.id)
  const selected=target?.id?threads.rows.find(t=>t.id===target.id):undefined
  const account=users.value?.accounts.find(a=>a.current)
  const expiredCount=users.value?.accounts.filter(a=>a.authorizationExpired).length??0
  const remaining=account?.quotas['7d']?.remaining
  const host=users.value?.host||'Mac'
  const go=(page:number)=>{navigated.current=true;setWatchAccount(undefined);setShow('');setTarget(undefined);setTab(page);setScope(undefined)}
  const open=(s:Selection)=>{
    navigated.current=true
    void local?.rememberEditor(s).catch(()=>{})
    if(!target||leaving)history.pushState({chat:true},'')
    setLeaving(false);setShow('');setTarget(s)
  }
  useTaskAlerts(threads.rows,target?.id,alerts,row=>{setTab(0);open(row)})
  const leave=()=>{
    navigated.current=true
    void local?.rememberEditor().catch(()=>{})
    setShow('')
    if(reducedMotion.matches||largeScreen.matches)setTarget(undefined)
    else setLeaving(true)
  }
  const back=()=>{if(history.state?.chat)history.back();else leave()}
  useEffect(()=>{
    if(!leaving)return
    const timer=setTimeout(()=>{setTarget(undefined);setLeaving(false)},380)
    return ()=>clearTimeout(timer)
  },[leaving])
  useEffect(()=>{
    const pop=()=>leave()
    window.addEventListener('popstate',pop)
    return ()=>window.removeEventListener('popstate',pop)
  },[])
  const busyRef=useRef(users.busy)
  busyRef.current=users.busy
  useEffect(()=>{
    let timer:number
    const schedule=()=>{
      clearTimeout(timer)
      timer=window.setTimeout(()=>{
        if(!document.hidden)busyRef.current?schedule():void users.run()
      },400)
    }
    const unsub=client.subscribe(e=>{if(e.event==='accounts'&&online)schedule()})
    return ()=>{clearTimeout(timer);unsub()}
  },[online,users.run])
  const close=()=>setShow('')
  const device=()=>setShow('device')
  const unlink=async()=>{
    setUnlinking(true)
    if(online)await client.request('unlink',{},2000).catch(()=>{})
    try{await client.unpair()}
    catch(e){setIssue(errorText(e));setUnlinking(false)}
  }
  return <main className="base">
    <WatchHandoff online={online} alerts={alerts} openThread={thread=>{setTab(0);open(thread)}} openAccount={(id,ticket)=>{
      go(1);setWatchAccount({id,ticket});void users.run()
    }}/>
    <div className={'deck'+(wide&&(tab===1||tab===3)?' expanded':'')+(target?leaving?' leaving':' inChat':'')+(split?' split'+(sidebar||!target?'':' collapsed'):'')}>
      <div className="base homeScreen" inert={!!target&&!leaving&&(!split||!sidebar)}>
        <div className="spread top">
          <button className="device" onClick={device}><span className="machine"><Monitor/><span role="img" aria-label={connection[status]} className={online?'light':disconnected?'light warn':'light pending'}/></span><span className="txt">{host}</span><span className="down"><ChevronDown/></span></button>
          {account&&<button className="quick" aria-label={'切换账号 '+account.name} onClick={()=>go(1)}><Avatar a={account}/><Digits value={remaining===undefined?'-':remaining+'%'}/><ArrowLeftRight/></button>}
        </div>
        {tab===0&&<Conversations current={target?.id} list={threads} open={open} create={()=>setShow('new')} online={online}/>}
        {tab===1&&<AccountPage key={watchAccount?.ticket} initial={watchAccount?.id} users={users} online={online} wide={wide} showStats={id=>{setScope(id);setTab(2)}}/>}
        {tab===2&&<Dashboard users={users} online={online} connection={connection[status]} initial={scope} threads={threads.rows}/>}
        {tab===3&&<>
          <div className="heading"><h1 className="pageTitle">设置</h1></div>
          <div className="scroll pad settings">
            <section className="settingsColumn">
            <h2 className="sub">设备</h2><Row icon={Monitor} title={host} desc={'云端中继 · '+connection[status]} onClick={device}/>
            {androidApp&&s3&&<>
              <Row icon={Watch} title="Xiaomi Watch S3" checked={s3.enabled}
                desc={s3.enabled?s3.status:'通过小米运动健康查看任务、回答问题和查询额度'}
                onClick={()=>location.assign('switchly://s3/'+(s3.enabled?'off':'on'))}/>
              <WatchInstall paired/>
              {s3.enabled&&!s3.ready&&<Row icon={RefreshCw} title="重试连接手表" onClick={()=>location.assign('switchly://s3/retry')}/>}
              {s3.enabled&&!alerts&&<div className="details modeHint">锁屏后继续连接，请开启「任务提醒与后台连接」。</div>}
            </>}
            <h2 className="sub">账号</h2>
            <Row icon={ArrowLeftRight} title="额度耗尽后自动切换账号" desc="任务因额度中断时，由 Mac 切换账号并打开原会话"
              checked={users.value?.autoSwitch??false} disabled={!online||!users.value?.accountActions||users.busy}
              onClick={()=>users.run('settings',{autoSwitch:!users.value?.autoSwitch})}/>
            {users.error&&<Problem message={users.error} retry={()=>void users.run()}/>}
            <h2 className="sub">发送方式</h2>
            <Segments options={['跟随','引导']} current={mode==='follow'?0:1} select={i=>{
              const next=i?'steer':'follow'
              setMode(next)
              localStorage.setItem('switchly:sendMode',next)
            }}/>
            <div className="details modeHint">{mode==='follow'?'当前任务结束后发送':'立即补充当前任务的指令'}</div>
            </section>
            <section className="settingsColumn">
            <h2 className="sub">显示</h2>
            <Row icon={dark?Moon:Sun} title="深色模式" checked={dark} onClick={toggleTheme}/>
            <Row icon={ImageMinus} title="清理图片缓存" desc={imageStatus} onClick={clearImages}/>
            {androidApp&&<>
              <h2 className="sub">应用</h2>
              <Row icon={Bell} title="任务提醒与后台连接" desc="任务状态变化或收到手表请求时通知" checked={alerts}
                onClick={()=>location.assign('switchly://alerts/'+(alerts?'off':'on'))}/>
              <Row icon={Download} title={latest?'更新到 '+latest:'检查更新'} desc={'当前版本 '+installed} onClick={checkForUpdates}/>
              <Row icon={Camera} title="相机与照片权限" onClick={()=>location.assign('switchly://permissions')}/>
            </>}
            <h2 className="sub">配对</h2>
            <Row icon={ScanLine} title="重新配对" desc="保留草稿和缓存" onClick={relink}/>
            <Row icon={Unlink} title="解除配对" onClick={()=>setShow('confirm')}/>
            </section>
          </div>
        </>}
        <nav className="tabs">{tabs.map(([name,Icon],i)=><button key={name} onClick={()=>go(i)} className={tab===i?'sel':''} aria-current={tab===i?'page':undefined}>
          <Icon/>{name}{i===1&&expiredCount>0&&<span className="expiredCount" aria-label={expiredCount+' 个账号授权失效'}>{expiredCount}</span>}
          {i===3&&latest&&<span className="updateDot" aria-label="有新版本"/>}
        </button>)}</nav>
      </div>
      {split&&!target&&<div className="foldStart">
        <button className="foldNew" disabled={!online} onClick={()=>setShow('new')}><SquarePen/>新建对话</button>
      </div>}
      {target&&drafts.has(draftsKey)&&<div className="base chatScreen" inert={leaving}>
        <Chat key={draftsKey} mode={mode} chooseProject={()=>setShow('new')} target={selected?{...selected,sentFrom:target.sentFrom}:target} cache={cache} accounts={()=>go(1)} online={online} back={back} open={open} refresh={()=>void threads.refresh()}
          usage={()=>go(2)} sessionUsage={users.value&&!!users.value.sessionUsage} sidebar={split?sidebar:undefined} toggleSidebar={toggleSidebar}
          host={host} connection={connection[status]} offline={disconnected&&!online} device={device}
          draft={drafts.get(draftsKey)!} change={changeDraft} draftError={draftIssues.get(draftsKey)}/>
      </div>}
    </div>
    {show==='device'&&<Sheet title="设备与连接" close={close}>
      <div className="step"><Wifi/>云端中继<span className="grow"/>{location.hostname}</div>
      <div className="step"><Monitor/><span className="txt">{host}</span><span className="grow"/>{connection[status]}</div>
      {!online&&cachedAt&&<div className="step muted"><CloudOff/>上次同步 {new Date(cachedAt).toLocaleString('zh-CN',{month:'numeric',day:'numeric',hour:'2-digit',minute:'2-digit',hour12:false})}</div>}
      {!online&&<Row icon={RefreshCw} title="重新连接" onClick={()=>{close();void client.connect()}}/>}
      <Row icon={ScanLine} title="重新配对" desc="保留草稿和缓存" onClick={()=>{close();relink()}}/>
      <Row icon={Unlink} title="解除配对" onClick={()=>setShow('confirm')}/>
    </Sheet>}
    {show==='confirm'&&<Sheet title="解除配对？" close={close}>
      <p className="blurb">此设备将清除配对信息、草稿和对话缓存。再次连接需重新扫码。</p>
      {issue&&<Problem message={issue}/>}
      <div className="cta"><button className="secondary" onClick={close}>取消</button>
        <button className="danger" disabled={unlinking} onClick={unlink}>解除配对</button></div>
    </Sheet>}
    {show==='new'&&<NewChat open={open} close={close} projects={threads.projects} rows={threads.rows}
      online={online} refresh={()=>void threads.refresh()}/>}
  </main>
}

function App(){
  const theme=useTheme()
  const [status,setStatus]=useState<Status>()
  const [replacement,setReplacement]=useState<string>()
  useLayoutEffect(()=>{
    const viewport=window.visualViewport
    if(!viewport)return
    const root=document.getElementById('root')!
    function adjust(){
      if(!viewport || viewport.scale!==1)return
      root.style.height=viewport.height+'px'
      root.style.top=viewport.offsetTop+'px'
      root.classList.toggle('keyboard',window.innerHeight-viewport.height>100)
    }
    adjust()
    viewport.addEventListener('resize',adjust)
    viewport.addEventListener('scroll',adjust)
    window.addEventListener('resize',adjust)
    return ()=>{
      viewport.removeEventListener('resize',adjust)
      viewport.removeEventListener('scroll',adjust)
      window.removeEventListener('resize',adjust)
    }
  },[])
  useEffect(()=>{
    const unsubscribe=client.subscribe(e=>{
      if(e.event==='relink'){setReplacement(e.link);return}
      if(e.event==='revoked'){void client.unpair().catch(()=>setStatus('error'));return}
      if(e.event!=='connection')return
      setStatus(client.status)
      if(client.status==='online')void client.request('device',{name:deviceName()}).catch(()=>{})
    })
    void client.connect()
    const reconnect=()=>client.resume()
    const scanned=(event:Event)=>setReplacement((event as CustomEvent<string>).detail)
    const pair=()=>{
      if(/^#(?:pair|relink)=/.test(location.hash))void client.connect()
    }
    document.addEventListener('visibilitychange',reconnect)
    window.addEventListener('online',reconnect)
    window.addEventListener('pageshow',reconnect)
    window.addEventListener('switchly:resume',reconnect)
    window.addEventListener('switchly:relink',scanned)
    window.addEventListener('hashchange',pair)
    return ()=>{
      unsubscribe();client.disconnect()
      document.removeEventListener('visibilitychange',reconnect)
      window.removeEventListener('online',reconnect)
      window.removeEventListener('pageshow',reconnect)
      window.removeEventListener('switchly:resume',reconnect)
      window.removeEventListener('switchly:relink',scanned)
      window.removeEventListener('hashchange',pair)
    }
  },[])
  if(!status)return <div className="empty">正在连接…</div>
  if(status==='unpaired'||status==='error'&&!client.local)return <Pair/>
  return <>
    <Workspace key={client.local?.id} status={status} relink={()=>setReplacement('')} {...theme}/>
    {replacement!==undefined&&<Relink key={replacement} link={replacement} close={()=>setReplacement(undefined)}/>}
  </>
}
createRoot(document.getElementById('root')!).render(<><App/>{androidApp&&<UpdateSheet/>}</>)
