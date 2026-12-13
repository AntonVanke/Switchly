import {useEffect,useLayoutEffect,useRef,useState} from 'react'
import {ArrowUp,Box,Brain,Check,ChevronDown,ChevronLeft,ChevronRight,Command,CornerDownRight,Ellipsis,Folder,Image,Layers,ListChecks,ListOrdered,Paperclip,Plus,RefreshCw,Square,SquarePen,X,Zap} from 'lucide-react'
import {client} from './transport'
import {type Draft,type Options,type HistoryCache,type Item,running,useHistory,useQuery} from './data'
import {Status,type Selection, newSelection} from './Conversations'
import {Activity,activityTitle,normalizeDepth} from './Activity'
import {Code} from './Code'
import {animate,reducedMotion} from './motion'
import {Gallery, ThreadMedia} from './Media'
import {Message, Prompt} from './Items'
import {StructuredText,toggleNumbers} from './StructuredText'
import {IconButton, Problem, Row, Sheet, errorText} from './ui'

const modelLabel=(name:string)=>name.replace(/^(GPT-\d+(?:\.\d+)?)-/i,'$1 ')
const photoTypes = 'image/png,image/jpeg,image/gif,image/webp'
const supported = photoTypes + ',.pdf,.txt,.csv,.json,.md,.markdown'
function encode(file:File){
  return new Promise<{name:string,mime:string,data:string}>((resolve,reject)=>{
    const reader = new FileReader()
    reader.onload=()=>resolve({name:file.name,mime:file.type,data:String(reader.result).split(',')[1]})
    reader.onerror=()=>reject(new Error('无法读取附件'))
    reader.readAsDataURL(file)
  })
}

function Attachment({file,remove}:{file:File,remove:()=>void}) {
  const [url,setUrl]=useState('')
  useEffect(()=>{
    if(!photoTypes.split(',').includes(file.type))return
    const src=URL.createObjectURL(file)
    setUrl(src)
    return ()=>URL.revokeObjectURL(src)
  },[file])
  return <button className="toolChip" onClick={remove} aria-label={'移除 '+file.name}>
    {url?<img className="thumb" src={url} alt={file.name}/>:<><Paperclip/><span className="txt">{file.name}</span></>}<X/>
  </button>
}

function repeatsPrompt(text:string, prompt:Item){
  const question=prompt.questions?.[0]
  if(!text||!question?.question||prompt.questions?.length!==1)return false
  const lines=text.split(/\r?\n/).map(line=>line.trim()).filter(Boolean)
  if(lines.shift()!==question.question.trim())return false
  const labels=question.options?.map(o=>o.label.trim())??[]
  return lines.every(line=>labels.includes(line.replace(/^([-*•]|\d+[.)、])\s*/,'').trim()))
}

function displayItems(items:Item[]){
  const groups:Item[][]=[]
  const pending=new Map<string,Item>()
  for(const item of items){
    const last=groups.at(-1)
    if(item.kind==='question'){
      if(last?.[0].kind==='assistant'&&repeatsPrompt(last[0].text,item))groups.pop()
      if(item.requestId&&last?.[0].kind==='question'&&!last[0].answered&&last[0].questions?.[0]?.question===item.questions?.[0]?.question)groups.pop()
    }
    if(item.requestId&&item.answered===undefined){pending.set(item.requestId,item);continue}
    if(item.kind==='activity'&&last?.[0].kind==='activity')last.push(item)
    else groups.push([item])
  }
  for(const item of pending.values())groups.push([item])
  return groups
}

type Props={online:boolean, target:Selection, back:()=>void, draft:Draft, draftError?:string, change:(d:Draft,expected?:Draft)=>void, open:(s:Selection)=>void, refresh:()=>void,
  host:string, connection:string, device:()=>void, cache:HistoryCache, options:ReturnType<typeof useQuery<Options>>}
export function Chat({online,target,back,draft,draftError,change,open,refresh,cache,options,host,connection,device}:Props){
  const {id:threadId,cwd}=target
  const history=useHistory(threadId,online,cache)
  const project=history.data?.project??target.project
  const [sheet,setSheet]=useState<'more'|'activity'|'model'|'add'|''>('')
  const [activityId,setActivityId]=useState<string>()
  const [working,setWorking]=useState(false)
  const [occupied,setOccupied]=useState(false)
  const [submitted,setSubmitted]=useState('')
  const [receipt,setReceipt]=useState('')
  const [error,setError]=useState('')
  const feed=useRef<HTMLDivElement>(null)
  const footer=useRef<HTMLDivElement>(null)
  const text=useRef<HTMLTextAreaElement>(null)
  const fileInput=useRef<HTMLInputElement>(null)
  const follow=useRef(true)
  const anchor=useRef(0)
  const pending=useRef<{top:number,lastUser?:string}|undefined>(
    target.sentFrom===undefined?undefined:{top:target.sentFrom}
  )
  const lastItem=useRef<string|undefined>(undefined)
  const textResize=useRef<Animation|undefined>(undefined)
  const didLayout=useRef(false)
  const [jump,setJump]=useState(false)
  const mounted=useRef(true)
  useEffect(()=>()=>{mounted.current=false},[])
  useEffect(()=>{
    if(!receipt)return
    const timer=setTimeout(()=>setReceipt(''),1800)
    return ()=>clearTimeout(timer)
  },[receipt])
  const close=()=>setSheet('')
  const showActivity=(id?:string)=>{setActivityId(id);setSheet('activity')}
  const items=history.data?.items||[]
  const groups=displayItems(items)
  const waiting=items.find(i=>i.requestId&&i.answered===undefined)
  const phase=waiting?'waiting':history.data?.state||'idle'
  const status=waiting?.kind==='approval'?'approval':phase
  const active=running(phase)
  const remoteTurn=active&&!history.data?.turnId
  const queued=history.data?.queued??[]
  const enqueue=!!history.data?.canQueue&&(remoteTurn||queued.length>0&&!active)
  const blocked=(remoteTurn&&!enqueue)||phase==='waiting'||!!threadId&&!history.synced
  const ready=!!(draft.text.trim()||draft.files.length)
  const models=options.value?.models||[]
  const current=active||!draft.model?history.data:draft
  const chosen=current?.model?models.find(m=>m.id===current.model):models.find(m=>m.isDefault)||models[0]
  const modelName=chosen?.name||current?.model
  const tools=options.value?.tools||[]
  const tool=tools.find(t=>t.id===draft.tool)
  const patch=(d:Partial<Draft>)=>change({...draft,...d})
  const edit=(text:string)=>patch({text})
  const scrollEnd=()=>{const el=feed.current;if(el){el.scrollTop=el.scrollHeight;follow.current=true;setJump(false)}}
  useLayoutEffect(()=>{
    const ta=text.current!
    const oldHeight=ta.offsetHeight
    textResize.current?.cancel()
    ta.style.height='auto'
    ta.style.height=ta.scrollHeight+'px'
    const height=ta.offsetHeight
    if(didLayout.current&&height!==oldHeight){
      textResize.current=animate(ta,[{height:oldHeight+'px'},{height:height+'px'}],210)
    }
    didLayout.current=true
  },[draft.text])
  useLayoutEffect(()=>{
    const el=feed.current
    if(!el)return
    const last=items.at(-1)?.id
    const appended=lastItem.current&&last&&last!==lastItem.current
    lastItem.current=last
    if(anchor.current){el.scrollTop+=el.scrollHeight-anchor.current;anchor.current=0;return}
    if(!follow.current){pending.current=undefined;return}
    const top=el.scrollTop
    scrollEnd()
    if(reducedMotion.matches){pending.current=undefined;return}
    const sent=pending.current
    const userID=sent&&items.findLast(i=>i.kind==='user')?.id
    const arrives=sent&&userID&&userID!==sent.lastUser
    const travel=Math.min(el.clientHeight,el.scrollTop-top)
    if((appended||arrives)&&travel>1){
      animate(el.querySelector('.feedLog'),[{transform:'translateY('+travel+'px)'},{transform:'none'}],arrives?395:220)
    }
    if(arrives){
      pending.current=undefined
      const bubbles=el.querySelectorAll<HTMLElement>('.sent')
      const bubble=bubbles.item(bubbles.length-1)
      if(bubble){
        const dy=sent.top-bubble.getBoundingClientRect().top
        animate(bubble,[{transform:'translateY('+dy+'px) scale(.95)',opacity:.18},
          {opacity:1,offset:.42},{transform:'none',opacity:1}],400)
      }
    }
    if(appended&&last){
      const recent=el.querySelector('.feedLog')?.lastElementChild
      if(recent&&!recent.matches('.sent,.stream'))animate(recent,[{transform:'translateY(10px)',opacity:.1},{transform:'none',opacity:1}],315)
    }
  },[history.data])
  useLayoutEffect(()=>{
    const el=feed.current!
    const bar=footer.current!
    const resize=()=>{
      el.style.setProperty('--footer-height',bar.offsetHeight+'px')
      if(follow.current&&!el.contains(document.activeElement))scrollEnd()
    }
    resize()
    const observer=new ResizeObserver(resize)
    observer.observe(el,{box:'border-box'})
    observer.observe(bar,{box:'border-box'})
    return ()=>observer.disconnect()
  },[])

  const run=async(method:string,params:Record<string,unknown>)=>{
    if(working)return
    setWorking(true);setError('');setReceipt('');setOccupied(false)
    if(method==='send'){
      pending.current={top:text.current!.getBoundingClientRect().top,lastUser:items.findLast(i=>i.kind==='user')?.id}
      follow.current=true
      animate(footer.current!.querySelector('.send'),[{scale:1},{scale:.954,offset:.34},{scale:1}],220)
    }
    try {
      const result=await client.request(method,{threadId:threadId||undefined,...params})
      if(method==='send'&&result.occupied){
        pending.current=undefined
        setOccupied(true)
        void history.refresh()
        return
      }
      if(method==='answer')setSubmitted(String(params.requestId))
      setReceipt(method==='enqueue'?'已加入原对话队列':method==='queued'?(result.cancelled?'已撤回':'已请求启动'):
        method==='send'?'Mac 已收到消息':method==='answer'?'已提交回答':'已请求停止')
      if(method==='send'||method==='enqueue'){
        change({...draft,text:'',files:[],tool:undefined},draft)
        if(!threadId&&mounted.current&&window.history.state?.chat){
          open({...target,id:result.threadId,sentFrom:pending.current?.top,
            title:draft.text.trim().slice(0,48)||draft.files[0]?.name||'新对话'})
        }
      }
      follow.current=true
      refresh()
      if(method==='answer')await history.refresh()
      else void history.refresh()
    }catch(e){
      if(method==='send')pending.current=undefined
      setError(errorText(e))
      if(method!=='stop')void history.refresh()
    }
    finally {setWorking(false)}
  }
  const send=async(queue=enqueue)=>{
    if(!ready||working||!online||blocked)return
    setWorking(true)
    try {
      const files=await Promise.all(draft.files.map(encode))
      if(!mounted.current)return
      await run(queue?'enqueue':'send',{
        text:draft.text.trim(), files:files.length?files:undefined, cwd:threadId?undefined:cwd,
        ...(queue?{tool:draft.tool}:{queueSupported:true,expectedTurnId:active?history.data?.turnId:undefined}),
        ...(active||queue?{}:{model:draft.model,depth:draft.depth,fast:draft.fast,tool:draft.tool})
      })
    }catch(e){setError(errorText(e));setWorking(false)}
  }
  const pick=(types:string)=>{
    close()
    const file=fileInput.current!
    file.accept=types;file.value='';file.click()
  }
  const addFiles=(files:FileList|null)=>{
    if(!files)return
    const next=[...draft.files,...Array.from(files)]
    if(next.length>16){setError('一次最多附加 16 个文件');return}
    if(next.some(f=>!photoTypes.split(',').includes(f.type)&&!/\.(pdf|txt|md|markdown|json|csv)$/i.test(f.name))){
      setError('支持 PNG、JPEG、GIF、WebP、PDF、TXT、Markdown、CSV 和 JSON');return
    }
    if(next.reduce((s,f)=>s+f.size,0)>8*1024*1024){setError('附件合计不能超过 8 MB');return}
    setError('');patch({files:next})
  }
  const logs=items.filter(i=>i.kind==='activity'||i.kind==='error')
  const last=logs.at(-1)
  const stop=()=>void run('stop',{turnId:history.data?.turnId})
  const moveTo=(top:number)=>{
    feed.current?.scrollTo({top,behavior:reducedMotion.matches?'instant':'smooth'})
  }
  const reply=()=>{
    const el=feed.current!
    const prompt=el.querySelector<HTMLElement>('.question:not(.previous)')
    if(prompt)moveTo(el.scrollTop+prompt.getBoundingClientRect().top-el.getBoundingClientRect().top-12)
    else moveTo(el.scrollHeight)
  }
  return <ThreadMedia thread={threadId}>
    <div className="spread chatHead">
      <IconButton icon={ChevronLeft} label="返回对话" onClick={back} kind=""/>
      <button className="grow" onClick={()=>showActivity()}>
        <span className="grow"><span className="chatTitle txt">{target.title}</span>
          <span className="crumb" aria-live="polite"><span className="txt">{project||'未归入项目'}</span>
            {history.data&&<><span>·</span><Status state={status}/></>}<ChevronDown/>
          </span>
        </span>
      </button>
      <IconButton icon={Ellipsis} label="对话选项" onClick={()=>setSheet('more')} kind=""/>
    </div>
    <div className="chatBody">
      <div className="scroll feed" ref={feed} onScroll={e=>{
        const el=e.currentTarget
        follow.current=el.scrollHeight-el.clientHeight-el.scrollTop<56
        setJump(!follow.current)
      }}>
        {history.data?.cursor&&<button className="link wide" disabled={history.busy||!online} onClick={()=>{
          anchor.current=feed.current?.scrollHeight||0
          void history.refresh(history.data?.cursor)
        }}>载入更早的消息</button>}
        {history.error&&<Problem message={history.error} retry={()=>void history.refresh()} />}
        {threadId&&!history.data&&history.busy&&<div className="empty">正在同步…</div>}
        {!threadId&&<div className="empty"><Folder/> {project||'未归入项目'}</div>}
        <div className="feedLog">
        {groups.map(group=>{
          const i=group[0]
          if(i.kind==='activity')return <div key={i.id} className="activityGroup">
            <button className="activity" onClick={()=>showActivity(i.id)}>
              <ListChecks/><span className="txt">{activityTitle(group)}</span><ChevronRight/>
            </button>
            <Gallery files={group.filter(row=>row.category==='image'&&row.resource)
              .map((row,n)=>({name:'图片 '+(n+1),resource:row.resource,picture:'view/'+row.id}))}/>
          </div>
          if(i.kind==='question'||i.kind==='approval')return <Prompt item={i} key={i.requestId||i.id} disabled={!online||working||!history.synced||i.requestId===submitted}
            answer={a=>void run('answer',{requestId:i.requestId,...a})}/>
          return <Message item={i} key={i.id}/>
        })}
        {active&&<div className="block">
          <button className="activity status" onClick={()=>showActivity()}><Status state={phase}/>{last?.title&&<span className="txt">· {last.title}</span>}<ChevronRight/></button>
          {phase==='running'&&last?.kind==='activity'&&last.detail&&<div className="code latest">
            <Code activity text={last.detail} language={last.category==='change'?'diff':last.category==='command'?'bash':''} resource={last.detailKey}/>
          </div>}
          {phase==='running'&&<div className="runningTrack" aria-hidden="true"/>}
        </div>}
        {phase==='idle'&&!!items.length&&<button className="activity" onClick={()=>showActivity()}><Status state={phase}/><ChevronRight/></button>}
        </div>
      </div>
      <div className="composerWrap" ref={footer}>
        {jump&&<IconButton kind="round jump" label="回到最新消息" icon={ChevronDown} onClick={()=>moveTo(feed.current!.scrollHeight)}/>}
        {working&&<div role="status" className="notice live">等待 Mac 确认…</div>}
        {receipt&&!error&&<div role="status" className="notice live"><Check/>{receipt}</div>}
        {(error||draftError)&&<Problem message={error||draftError!}/>}
        {!working&&occupied&&ready&&!enqueue&&<div role="status" className="notice">
          <span className="grow">Mac 正占用原对话，排队将沿用原模型</span>
          <button className="link" disabled={blocked||!online} onClick={()=>void send(true)}>排队发送</button>
        </div>}
        {!working&&!!queued.length&&<div className="notice live">
          <span className="grow">待执行 · {queued.length} 条</span>
          {!active&&<button className="link" disabled={blocked||!online}
            onClick={()=>void run('queued',{action:'start',token:queued[0]})}>尝试启动</button>}
          <button className="link" disabled={!online||!history.synced}
            onClick={()=>void run('queued',{action:'cancel',token:queued.at(-1)})}>{queued.length>1?'撤回末条':'撤回'}</button>
        </div>}
        <div className="composer">
          <input type="file" ref={fileInput} hidden multiple onChange={e=>addFiles(e.target.files)}/>
          {(draft.files.length>0||tool)&&<div className="picks">
            {draft.files.map((f,k)=><Attachment file={f} key={k} remove={()=>patch({files:draft.files.filter((_,i)=>i!==k)})}/>)}
            {tool&&<button className="toolChip" onClick={()=>patch({tool:undefined})}><Command/><span className="txt">{tool.name}</span><X/></button>}
          </div>}
          <StructuredText inputRef={text} rows={1} value={draft.text} disabled={working} aria-label="消息" edit={edit}
            placeholder={!online?'写下草稿…':enqueue?'排到原对话的下一轮…':remoteTurn?'写下草稿…':phase==='waiting'?'补充消息…':active?'引导当前任务…':'和 ChatGPT 对话…'}
            onKeyDown={e=>{if(e.key==='Enter'&&(e.metaKey||e.ctrlKey)&&!e.nativeEvent.isComposing){e.preventDefault();void send()}}}/>
          <div className="tools">
            <IconButton icon={Plus} label="附件与插件" disabled={working} onClick={()=>setSheet('add')}/>
            <button type="button" className="ic numbers" aria-label="有序列表" disabled={working}
              onMouseDown={e=>e.preventDefault()} onClick={()=>toggleNumbers(text.current!,edit)}><ListOrdered/></button>
            <div className="grow"/>
            <button className="model" onClick={()=>setSheet('model')} disabled={working} aria-label="模型、速度和思考深度">
              <span className="txt">{modelLabel(modelName||'模型')}</span>{current?.fast&&<Zap/>}{current?.depth&&<i>{normalizeDepth(current.depth)}</i>}<ChevronDown/>
            </button>
            {enqueue&&ready?<button className="queueSend" onClick={()=>void send(true)} disabled={!online||working||blocked}>排队发送</button>
              :active&&!ready&&!remoteTurn?<IconButton kind="circle stop" icon={Square} label="停止执行" disabled={working||!online||blocked} onClick={stop}/>
              :<IconButton kind="circle send" icon={working?RefreshCw:active?CornerDownRight:ArrowUp} label={active?'发送引导':'发送'} onClick={()=>void send()} disabled={!online||!ready||working||blocked}/>}
          </div>
        </div>
      </div>
    </div>
    {sheet==='add'&&<Sheet title="附件与工具" close={close}>
      <Row icon={Image} title="照片或拍摄" onClick={()=>pick(photoTypes)}/>
      <Row icon={Paperclip} title="上传文件" desc="合计不超过 8 MB" onClick={()=>pick(supported)}/>
      <h4>插件与工具</h4>
      {options.error&&<Problem message={options.error} retry={()=>void options.run()}/>}
      {!tools.length&&!options.error&&<div className="details">{options.busy?'正在读取…':'Mac 未提供可用工具'}</div>}
      {tools.map(t=><Row key={t.id} disabled={active} icon={Command} title={t.name} checked={draft.tool===t.id} onClick={()=>{patch({tool:draft.tool===t.id?undefined:t.id});close()}}/>)}
    </Sheet>}
    {sheet==='model'&&<Sheet title="模型与思考" close={close}>
      {active&&<div className="details">当前任务结束后可更改模型</div>}
      {options.error&&<Problem message={options.error} retry={()=>void options.run()}/>}
      {!models.length&&!options.error&&<div className="details">{options.busy?'正在读取…':'使用 Mac 当前设置'}</div>}
      {!!models.length&&<div className="modelSettings">
        <label className="settingLine"><Box/><span>模型</span>
          <span className="settingValue"><span className="txt">{modelLabel(modelName||'选择模型')}</span><ChevronDown/></span>
          <select aria-label="选择模型" disabled={active} value={chosen?.id||''} onChange={event=>{
            const next=models.find(m=>m.id===event.target.value)
            if(next)patch({model:next.id,depth:next.depths.includes(current?.depth||'')?current?.depth:undefined,fast:next.fast?current?.fast:undefined})
          }}>
            {!chosen&&<option disabled value="">{modelName||'选择模型'}</option>}
            {models.map(m=><option key={m.id} value={m.id}>{modelLabel(m.name)}</option>)}
          </select>
        </label>
        {!!chosen?.depths.length&&<label className="settingLine"><Brain/><span>思考深度</span>
          <span className="settingValue">{normalizeDepth(current?.depth||'auto')}<ChevronDown/></span>
          <select aria-label="思考深度" disabled={active} value={current?.depth||(chosen.depths.includes('auto')?'auto':'')}
            onChange={event=>patch({model:chosen.id,depth:event.target.value||undefined,fast:current?.fast})}>
            {!chosen.depths.includes('auto')&&<option value="">自动</option>}
            {chosen.depths.map(d=><option value={d} key={d}>{normalizeDepth(d)}</option>)}
          </select>
        </label>}
        {chosen?.fast&&<button className="settingLine" role="switch" aria-checked={!!current?.fast} disabled={active}
           onClick={()=>patch({model:chosen.id,fast:!current?.fast,depth:current?.depth})}>
          <Zap/><span>快速模式</span><span className="speedToggle"/>
        </button>}
      </div>}
    </Sheet>}
    {sheet==='more'&&<Sheet title={target.title} close={close}>
      <Row icon={ListChecks} title="活动详情" onClick={()=>showActivity()}/>
      <Row icon={Layers} title="模型与思考" desc={modelName} onClick={()=>setSheet('model')}/>
      <Row icon={SquarePen} title="新建对话" desc={project||'未归入项目'} onClick={()=>{close();open(newSelection(project,cwd))}}/>
      {threadId&&<Row icon={RefreshCw} title="同步最新消息" onClick={()=>{close();void history.refresh()}}/>}
    </Sheet>}
    {sheet==='activity'&&<Activity state={status} target={target} history={history.data} models={models}
      logs={activityId?groups.find(group=>group.some(item=>item.id===activityId))??logs:logs}
      host={host} connection={connection} device={device} close={close}
      stop={active&&!working&&online&&!blocked?stop:undefined} reply={phase==='waiting'?reply:undefined}/>}
  </ThreadMedia>
}
