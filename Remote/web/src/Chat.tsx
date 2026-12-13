import {useEffect,useLayoutEffect,useRef,useState} from 'react'
import {ArrowUp,Check,ChevronDown,ChevronLeft,ChevronRight,Command,CornerDownRight,Ellipsis,Folder,Image,Layers,ListChecks,Paperclip,Plus,RefreshCw,Square,SquarePen,X,Zap} from 'lucide-react'
import {client} from './transport'
import {type Draft,type Options,type HistoryCache,type Item,running,useHistory,useQuery} from './data'
import {Status,type Selection, newSelection} from './Conversations'
import {Activity,activityTitle,normalizeDepth} from './Activity'
import {Code} from './Code'
import {animate,reducedMotion} from './motion'
import {Gallery, ThreadMedia} from './Media'
import {Message, Prompt} from './Items'
import {Elapsed} from './Elapsed'
import {routeSend,type SendMode} from './sendMode'
import {StructuredText} from './StructuredText'
import {IconButton, Problem, Row, Sheet, errorText} from './ui'

import {ModelChooser,modelLabel} from './ModelChooser'
import {PhotoEditor,photoTypes,useFileURL} from './PhotoEditor'
import {PhotoPicker,Screenshot,useScreenshot} from './PhotoPicker'
const supported = photoTypes + ',.pdf,.txt,.csv,.json,.md,.markdown'
function encode(file:File){
  return new Promise<{name:string,mime:string,data:string}>((resolve,reject)=>{
    const reader = new FileReader()
    reader.onload=()=>resolve({name:file.name,mime:file.type,data:String(reader.result).split(',')[1]})
    reader.onerror=()=>reject(new Error('无法读取附件'))
    reader.readAsDataURL(file)
  })
}

function Attachment({file,remove,edit}:{file:File,remove:()=>void,edit:()=>void}) {
  const image=photoTypes.split(',').includes(file.type)
  const src=useFileURL(image?file:undefined)
  return image?<div className="draftPhoto">
    <button onClick={edit} aria-label={'编辑 '+file.name}><img className="thumb" src={src||undefined} alt={file.name}/></button>
    <IconButton icon={X} label={'移除 '+file.name} onClick={remove}/>
  </div>:<button className="toolChip" onClick={remove} aria-label={'移除 '+file.name}>
    <Paperclip/><span className="txt">{file.name}</span><X/>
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

type Props={mode:SendMode,online:boolean, target:Selection, back:()=>void, draft:Draft, draftError?:string, change:(d:Draft,expected?:Draft)=>void, open:(s:Selection)=>void, refresh:()=>void,
  host:string, connection:string, device:()=>void, cache:HistoryCache, options:ReturnType<typeof useQuery<Options>>}
export function Chat({mode,online,target,back,draft,draftError,change,open,refresh,cache,options,host,connection,device}:Props){
  const {id:threadId,cwd}=target
  const history=useHistory(threadId,online,cache)
  const project=history.data?.project??target.project
  const [sheet,setSheet]=useState<'more'|'activity'|'model'|'add'|'photos'|''>('')
  const {id:shotId,shot,setShot}=useScreenshot()
  const [editor,setEditor]=useState<{file:File,replace?:number}>()
  const [activityId,setActivityId]=useState<string>()
  const [working,setWorking]=useState(false)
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
  const route=routeSend(mode,active,!!history.data?.canQueue,!!history.data?.canSteer||!remoteTurn,!!queued.length)
  const enqueue=route==='enqueue'
  const blocked=phase==='waiting'||!!threadId&&!history.synced
  const pendingQueue=!active&&queued.length>0&&phase==='idle'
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
    setWorking(true);setError('');setReceipt('')
    if(method==='send'){
      pending.current={top:text.current!.getBoundingClientRect().top,lastUser:items.findLast(i=>i.kind==='user')?.id}
      follow.current=true
      animate(footer.current!.querySelector('.send'),[{scale:1},{scale:.954,offset:.34},{scale:1}],220)
    }
    try {
      const args={threadId:threadId||undefined,...params}
      let result=await client.request(method,args)
      if(method==='send'&&result.occupied){
        if(params.mode!=='follow')throw Error('当前桌面任务无法引导')
        result=await client.request('enqueue',args)
      }
      if(result.queued)pending.current=undefined
      if(method==='answer')setSubmitted(String(params.requestId))
      setReceipt(result.queued||method==='enqueue'?'已加入队列':method==='queued'?(result.cancelled?'已撤回':'已请求启动'):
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
    if(!ready||working||!online||blocked||!queue&&route==='unavailable')return
    setWorking(true)
    try {
      const files=await Promise.all(draft.files.map(encode))
      if(!mounted.current)return
      await run(queue?'enqueue':'send',{
        mode:queue||!active?'follow':'steer', text:draft.text.trim(), files:files.length?files:undefined, cwd:threadId?undefined:cwd,
        ...(queue?{tool:draft.tool}:{queueSupported:true,expectedTurnId:active?(history.data?.turnId??history.data?.steerTurnId):undefined}),
        ...(active||queue?{}:{model:draft.model,depth:draft.depth,fast:draft.fast,tool:draft.tool})
      })
    }catch(e){setError(errorText(e));setWorking(false)}
  }
  const pick=(types:string)=>{
    close()
    const file=fileInput.current!
    file.accept=types;file.value='';file.click()
  }
  const addFiles=(files:FileList|File[]|null,replace?:number)=>{
    if(!files?.length)return false
    const next=[...draft.files]
    next.splice(replace??next.length,replace==null?0:1,...Array.from(files))
    if(next.length>16){setError('一次最多附加 16 个文件');return false}
    if(next.some(f=>!photoTypes.split(',').includes(f.type)&&!/\.(pdf|txt|md|markdown|json|csv)$/i.test(f.name))){
      setError('支持 PNG、JPEG、GIF、WebP、PDF、TXT、Markdown、CSV 和 JSON');return false
    }
    if(next.reduce((s,f)=>s+f.size,0)>8*1024*1024){setError('附件合计不能超过 8 MB');return false}
    setError('');patch({files:next})
    return true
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
            {history.data&&<><span>·</span>{pendingQueue?<span>待执行</span>:<Status state={status}/>}
              {(active||phase==='waiting')&&<Elapsed task={history.data} ticking={online&&!history.data.cachedAt}/>}</>}<ChevronDown/>
          </span>
        </span>
      </button>
      <IconButton icon={Ellipsis} label="对话选项" onClick={()=>setSheet('more')} kind=""/>
    </div>
    <div className="chatBody" data-shot={working?undefined:shotId}>
      <div className="scroll feed" ref={feed} onScroll={e=>{
        const el=e.currentTarget
        follow.current=el.scrollHeight-el.clientHeight-el.scrollTop<56
        setJump(!follow.current)
      }}>
        {history.data?.cursor&&<button className="link wide" disabled={history.busy||!online} onClick={()=>{
          anchor.current=feed.current?.scrollHeight||0
          void history.refresh(history.data?.cursor)
        }}>载入更早的消息</button>}
        {online&&history.error&&<Problem message={history.error} retry={()=>void history.refresh()} />}
        {threadId&&!history.data&&<div className="empty">{online?'正在同步…':'等待 Mac 同步'}</div>}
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
        {active&&!history.data?.cachedAt&&<div className="block">
          <button className="activity status" onClick={()=>showActivity()}><Status state={phase}/>{last?.title&&<span className="txt">· {last.title}</span>}<ChevronRight/></button>
          {phase==='running'&&last?.kind==='activity'&&last.detail&&<div className="code latest">
            <Code activity text={last.detail} language={last.category==='change'?'diff':last.category==='command'?'bash':''} resource={last.detailKey}/>
          </div>}
          {phase==='running'&&<div className="runningTrack" aria-hidden="true"/>}
        </div>}
        {phase==='idle'&&!pendingQueue&&!!items.length&&<button className="activity" onClick={()=>showActivity()}><Status state={phase}/><Elapsed task={history.data} ticking={false}/><ChevronRight/></button>}
        </div>
      </div>
      <div className="composerWrap" ref={footer}>
        {shot&&!working&&!sheet&&!editor&&<Screenshot file={shot} edit={()=>{setEditor({file:shot});setShot(undefined)}} close={()=>setShot(undefined)}/>}

        {jump&&<IconButton kind="round jump" label="回到最新消息" icon={ChevronDown} onClick={()=>moveTo(feed.current!.scrollHeight)}/>}
        {working&&<div role="status" className="notice live">等待 Mac 确认…</div>}
        {receipt&&!error&&<div role="status" className="notice live"><Check/>{receipt}</div>}
        {(error||draftError)&&<Problem message={error||draftError!}/>}
        {ready&&route==='unavailable'&&online&&history.synced&&<div role="status" className="notice">
          当前任务不支持引导{history.data?.canQueue&&<button className="link" disabled={blocked||working} onClick={()=>void send(true)}>改为跟随</button>}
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
            {draft.files.map((f,k)=><Attachment file={f} key={k} edit={()=>{if(!working)setEditor({file:f,replace:k})}} remove={()=>patch({files:draft.files.filter((_,i)=>i!==k)})}/>)}
            {tool&&<button className="toolChip" onClick={()=>patch({tool:undefined})}><Command/><span className="txt">{tool.name}</span><X/></button>}
          </div>}
          <StructuredText inputRef={text} rows={1} value={draft.text} disabled={working} aria-label="消息" edit={edit}
            onPaste={e=>{
              const images=Array.from(e.clipboardData.files).filter(f=>f.type.startsWith('image/'))
              if(images.length){e.preventDefault();addFiles(images)}
            }}
            placeholder={!online?'写下草稿…':enqueue?'跟随当前任务…':route==='unavailable'?'写下草稿…':phase==='waiting'?'补充消息…':active?'引导当前任务…':'和 ChatGPT 对话…'}
            onKeyDown={e=>{if(e.key==='Enter'&&(e.metaKey||e.ctrlKey)&&!e.nativeEvent.isComposing){e.preventDefault();void send()}}}/>
          <div className="tools">
            <IconButton icon={Plus} label="附件与插件" disabled={working} onClick={()=>setSheet('add')}/>
            <div className="grow"/>
            <button className="model" onClick={()=>setSheet('model')} disabled={working} aria-label="模型、速度和思考深度">
              <span className="txt">{modelLabel(modelName||'模型')}</span>{current?.fast&&<Zap/>}{current?.depth&&<i>{normalizeDepth(current.depth)}</i>}<ChevronDown/>
            </button>
            {active&&!ready&&!remoteTurn?<IconButton kind="circle stop" icon={Square} label="停止执行" disabled={working||!online||blocked} onClick={stop}/>
              :<IconButton kind="circle send" icon={working?RefreshCw:route==='steer'?CornerDownRight:ArrowUp} label={enqueue?'跟随发送':active?'发送引导':'发送'} onClick={()=>void send()} disabled={!online||!ready||working||blocked||route==='unavailable'}/>}
          </div>
        </div>
      </div>
    </div>
    {sheet==='photos'&&<PhotoPicker close={close} add={addFiles} remaining={16-draft.files.length} shot={shot}/>}
    {editor&&<PhotoEditor file={editor.file} label={editor.replace==null?'加入草稿':'完成'} close={()=>setEditor(undefined)}
      save={file=>{
        if(!addFiles([file],editor.replace))throw Error('请减少已选附件，合计不能超过 8 MB')
        setEditor(undefined)
      }}/>}
    {sheet==='add'&&<Sheet title="附件与工具" close={close}>
      <Row icon={Image} title="照片或拍摄" disabled={draft.files.length>=16} onClick={()=>setSheet('photos')}/>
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
      {!!models.length&&<ModelChooser models={models} chosen={chosen} depth={current?.depth} fast={current?.fast}
        disabled={active} update={patch}/>}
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
