import {useEffect,useRef,useState} from 'react'
import {Bluetooth,Check,CloudSync,Download,FileDown,KeyRound,LogOut,QrCode,RefreshCw,Smartphone,Trash2,Watch} from 'lucide-react'
import type {Thread,Phase} from './data'
import {client} from './transport'
import {Row,Sheet} from './ui'
import {createS3Bridge} from './s3'

export const installed=navigator.userAgent.match(/SwitchlyAndroid\/(\d+\.\d+\.\d+)/)?.[1]
export const androidApp=!!installed
const names={
  idle:'检查更新',checking:'正在检查更新',current:'已是最新版本',available:'发现新版本',
  downloading:'正在下载',verifying:'正在验证安装包',ready:'下载完成',permission:'请允许安装应用',
  invalid:'安装包验证失败',failed:'下载失败',installFailed:'无法打开安装程序',error:'检查更新失败'
}
type DownloadState={phase:keyof typeof names,size:number,bytes:number}
type Phone=Window&{switchlyUpdate?:string,switchlyAlerts?:boolean,switchlyDownload?:DownloadState,switchlyThread?:string,
  switchlyS3?:{enabled:boolean,ready:boolean,status:string,installed?:boolean|null,launching?:boolean},
  switchlyInstaller?:{fitness:boolean,busy:boolean,installing:boolean,progress:number,result:string,
    synced:boolean,count:number,saved:boolean,storedCount:number,storageError:boolean}}
const phone=window as Phone
let channel:MessagePort|undefined
const pendingAlerts=new Map<string,string>()
function alertTask(id:string,state:string){
  if(channel)channel.postMessage(id+':'+state)
  else pendingAlerts.set(id,state)
}
export function alertHandoff(id:string,kind:'thread'|'account'|'clear'){
  alertTask(id,kind==='thread'?'handoffThread':kind==='account'?'handoffAccount':'handoffClear')
}
if(androidApp)window.addEventListener('message',e=>{
  if(e.data!=='switchly:events'||!e.ports.length||e.source)return
  channel?.close()
  channel=e.ports[0]
  const port=channel
  const bridge=createS3Bridge((method,args,timeout)=>client.request(method,args,timeout),
    ()=>channel===port&&phone.switchlyS3?.enabled&&client.status==='online'?client.local?.id||'':'',
    target=>window.dispatchEvent(new CustomEvent('switchly:s3handoff',{detail:target})))
  port.onmessage=({data})=>{
    if(typeof data!=='string'||!data.startsWith('s3:')||!phone.switchlyS3?.enabled)return
    void bridge(data.slice(3)).then(reply=>{
      if(port===channel&&phone.switchlyS3?.enabled)port.postMessage('s3:'+reply)
    }).catch(()=>{})
  }
  channel.start()
  for(const [id,state] of pendingAlerts)alertTask(id,state)
  pendingAlerts.clear()
})

export function useAndroidUpdate(){
  const read=()=>({latest:phone.switchlyUpdate||'',download:phone.switchlyDownload,alerts:!!phone.switchlyAlerts,s3:phone.switchlyS3,installer:phone.switchlyInstaller})
  const [value,set]=useState(read)
  useEffect(()=>{
    if(!androidApp)return
    const refresh=()=>set(read())
    window.addEventListener('switchly:update',refresh)
    refresh()
    return ()=>window.removeEventListener('switchly:update',refresh)
  },[])
  return value
}
export const checkForUpdates=()=>window.dispatchEvent(new Event('switchly:check'))
const update=()=>location.assign('switchly://install')
const check=()=>location.assign('switchly://updates')
const mb=(size:number)=>(size/1048576).toFixed(1)+' MB'

type WatchInstallProps={paired?:boolean,navigate?:(url:string)=>void}
export function WatchInstall({paired=false,navigate=url=>location.assign(url)}:WatchInstallProps){
  const {s3,installer}=useAndroidUpdate()
  const [open,setOpen]=useState(false)
  if(!androidApp||!installer||!s3)return null
  const canLaunch=paired&&s3.enabled&&s3.ready&&s3.installed
  const {installing:active,busy,synced,count,saved,storedCount,storageError}=installer
  const local=saved&&!storageError&&storedCount>0
  const select=local||synced
  const summary=local
    ? count>storedCount?`已同步 ${count} 台设备 · 本机已保存 ${storedCount} 台`:`本机已保存 ${storedCount} 台手表 · 可离线安装`
    : count>0?`已同步 ${count} 台设备`:''
  const install=()=>navigate(select||storageError?'switchly://s3/devices':'switchly://s3/login')
  return <>
    {paired?<Row icon={Download} title={active?'查看安装进度':canLaunch?'管理手表应用':'安装到手表'} onClick={()=>setOpen(true)}/>:
      <button className="link scan" onClick={()=>setOpen(true)}><Watch/>{active?'查看安装进度':'安装到手表'}</button>}
    {open&&<Sheet title="Xiaomi Watch S3" close={()=>setOpen(false)}>
      <div className="s3Install">
        <div className="s3Badge" aria-hidden="true"><svg viewBox="0 0 96 96" width="72" height="72" fill="none" strokeWidth="8" strokeLinecap="round" strokeLinejoin="round">
          <path d="M22 36H74L60 22" stroke="#cafa68"/><path d="M74 60H22L36 74" stroke="#55eaca"/>
        </svg></div>
        <h2>Switchly</h2>
        <span className="muted">内置手表版 v{installed}</span>
        {paired&&s3.enabled&&!active&&<div className={canLaunch?'s3Ready':'muted'} role="status">{s3.status}</div>}
        {!active&&select&&<div className="s3Devices" role="status">
          {summary?<span className="s3Ready"><Check/>{summary}</span>:<span className="muted">未找到匹配的手表</span>}
        </div>}
        {!active&&!select&&!storageError&&<p className="blurb">只需首次授权，今后可直接离线安装。<br/>设备密钥加密保存在本机。</p>}
        {!active&&storageError&&<p className="s3StorageError" role="alert">无法读取本地手表记录。若重试仍失败，请移除本地手表后重新同步。</p>}
        {active&&<progress aria-label="安装包传输进度" max={100} value={installer.progress>=0?installer.progress:undefined}/>}
      </div>
      {installer.result&&<p className="s3Result" role="status">{installer.result}</p>}
      {active?<button className="secondary wide s3Action" onClick={()=>navigate('switchly://s3/cancel')}>停止连接</button>:<>
        <button className="primary wide s3Action" onClick={install} disabled={busy||(synced&&!local&&!count)}>
          {storageError?<><RefreshCw/>重新读取本地手表</>:select?<><Bluetooth/>选择手表并安装</>:<><QrCode/>登录小米账号并同步</>}
        </button>
        {canLaunch&&<Row icon={Watch} title={s3.launching?'正在打开…':'在手表上打开'} disabled={s3.launching||busy} onClick={()=>navigate('switchly://s3/launch')}/>}
        {select&&<Row icon={CloudSync} title="重新同步设备" disabled={busy} onClick={()=>navigate('switchly://s3/sync')}/>}
        {paired&&!canLaunch&&<Row icon={RefreshCw} title={s3.enabled?'检查安装状态':'开启手表连接并检测'} disabled={busy} onClick={()=>navigate('switchly://s3/retry')}/>}
        {installer.fitness&&<Row icon={Smartphone} title="打开小米运动健康" disabled={busy} onClick={()=>navigate('switchly://s3/fitness')}/>}
        {synced&&<Row icon={LogOut} title="退出小米账号" desc={local?'保留本机已保存的手表':undefined} disabled={busy} onClick={()=>navigate('switchly://s3/logout')}/>}
        {(saved||storageError)&&<Row icon={Trash2} title="移除本地手表" disabled={busy} onClick={()=>navigate('switchly://s3/forget')}/>}
        <div className="s3Extras">
          <Row icon={KeyRound} title="使用设备密钥安装" disabled={busy} onClick={()=>navigate('switchly://s3/install')}/>
          <Row icon={FileDown} title="保存 RPK 到手机" disabled={busy} onClick={()=>navigate('switchly://s3/save')}/>
        </div>
      </>}
    </Sheet>}
  </>
}

export function UpdateSheet(){
  const [open,setOpen]=useState(false)
  const {latest,download}=useAndroidUpdate()
  useEffect(()=>{
    function show(){
      setOpen(true)
      if(!latest||download?.phase==='error')check()
      else if(!['checking','downloading','verifying'].includes(download?.phase||''))update()
    }
    window.addEventListener('switchly:check',show)
    return ()=>window.removeEventListener('switchly:check',show)
  },[latest,download?.phase])
  if(!open)return null
  const phase=(!download||download.phase==='idle')?(latest?'available':'checking'):download.phase
  const progress=phase==='downloading'&&download
  const busy=!!progress||phase==='checking'||phase==='verifying'
  const percent=progress&&progress.size>0?Math.min(100,Math.floor(progress.bytes*100/progress.size)):undefined
  const repeat=['failed','invalid','installFailed'].includes(phase)
  const ready=['ready','permission'].includes(phase)
  return <Sheet title="软件更新" close={()=>setOpen(false)}>
    <div className="updatePanel">
      <img alt="" src="/icon-192.png"/>
      <h2>Switchly</h2>
      <div className="muted">v{installed}{latest?' → v'+latest:''}</div>
      <div className="updateState" role="status">
        {phase==='current'?<Check/>:busy?<RefreshCw className="spinning"/>:null}
        {names[phase]}{percent!==undefined?' · '+percent+'%':''}
      </div>
      {!!progress&&<><progress max={100} value={percent}/><div className="muted">{mb(progress.bytes)}{progress.size>0?' / '+mb(progress.size):''}</div></>}
    </div>
    {!busy&&(phase==='current'?<button className="primary wide" onClick={()=>setOpen(false)}>完成</button>:
      <button className="primary wide" onClick={phase==='error'||!latest?check:update}>
        {phase==='error'||repeat?<RefreshCw/>:<Download/>}
        {phase==='error'?'重新检查':repeat?'重试':ready?'继续安装':'下载并安装'}
      </button>)}
    {latest&&<button className="link wide" onClick={()=>location.assign('https://github.com/AntonVanke/Switchly/releases/tag/v'+latest)}>查看更新内容</button>}
  </Sheet>
}

const active=(state:Phase)=>['running','thinking','reconnecting','waiting'].includes(state)
export function useTaskAlerts(rows:Thread[],selected:string|undefined,enabled:boolean,open:(t:Thread)=>void){
  const last=useRef(new Map<string,Phase>())
  const current=useRef({rows,selected,open})
  current.current={rows,selected,open}
  useEffect(()=>{
    if(!androidApp)return
    const reveal=()=>{
      const id=phone.switchlyThread
      const t=current.current.rows.find(t=>t.id===id)
      if(!t)return
      delete phone.switchlyThread
      current.current.open(t)
    }
    reveal()
    window.addEventListener('switchly:open',reveal)
    return ()=>window.removeEventListener('switchly:open',reveal)
  },[rows])
  useEffect(()=>{
    if(!enabled){last.current.clear();pendingAlerts.clear();return}
    const heartbeat=()=>{client.resume(true);window.dispatchEvent(new Event('switchly:sync'))}
    window.addEventListener('switchly:heartbeat',heartbeat)
    return ()=>window.removeEventListener('switchly:heartbeat',heartbeat)
  },[enabled])
  useEffect(()=>{
    if(!enabled)return
    const seen=last.current
    for(const {id,state,cachedAt} of rows){
      if(cachedAt)continue
      const previous=seen.get(id)
      seen.set(id,state)
      if(previous===state)continue
      if(id===selected&&!document.hidden){if(previous==='waiting')alertTask(id,'clear');continue}
      if(state==='waiting'||(previous&&active(previous)&&!active(state)))alertTask(id,state)
      else if(previous==='waiting')alertTask(id,'clear')
    }
  },[enabled,rows,selected])
  useEffect(()=>{
    if(!enabled||!selected)return
    const clear=()=>{if(!document.hidden)alertTask(selected,'clear')}
    clear()
    document.addEventListener('visibilitychange',clear)
    return ()=>document.removeEventListener('visibilitychange',clear)
  },[enabled,selected])
}
