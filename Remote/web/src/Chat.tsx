import {useEffect,useLayoutEffect,useRef,useState} from 'react'
import {ArrowUp,Clock3,CloudOff,ClipboardList,PanelLeftClose,PanelLeftOpen,ChevronDown,ChevronLeft,ChevronRight,Command,CornerDownRight,Ellipsis,Folder,Layers,ListChecks,Paperclip,Plus,Play,RefreshCw,Square,SquarePen,X,Zap} from 'lucide-react'
import {ToolMenu,GoalMenu,ServerMenu,newSketch} from './ToolMenu'
import {client} from './transport'
import {type Draft,type Options,type HistoryCache,type Item,running,useHistory,useQuery} from './data'
import {Status,type Selection, newSelection} from './Conversations'
import {Activity,activityTitle,normalizeDepth} from './Activity'
import {Code} from './Code'
import {animate,reducedMotion} from './motion'
import {Gallery, ThreadMedia} from './Media'
import {resolveQuestions,formatAnswerDraft,type AnswerDraft} from './questions'
import {Message, Prompt} from './Items'
import {Elapsed} from './Elapsed'
import {routeSend,type SendMode} from './sendMode'
import {StructuredText} from './StructuredText'
import {IconButton, Problem, Row, Sheet, errorText} from './ui'

import {ModelChooser,modelLabel} from './ModelChooser'
import {PhotoEditor,photoTypes,useFileURL} from './PhotoEditor'
import {PhotoPicker,Screenshot,useScreenshot} from './PhotoPicker'
import {uploadFiles} from './upload'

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
    if(item.kind==='image'&&last?.[0].kind==='image')last.push(item)
    else if(item.kind==='activity'&&last?.[0].kind==='activity'&&(item.category==='image')===(last[0].category==='image'))last.push(item)
    else groups.push([item])
  }
  for(const item of pending.values())groups.push([item])
  return groups
}

type Props={mode:SendMode,online:boolean,offline:boolean, target:Selection, back:()=>void, draft:Draft, draftError?:string, change:(d:Draft,expected?:Draft)=>void, open:(s:Selection)=>void, refresh:()=>void,
  usage:()=>void,sidebar?:boolean,toggleSidebar:()=>void,host:string, connection:string, device:()=>void, cache:HistoryCache, options:ReturnType<typeof useQuery<Options>>}
export function Chat({mode,online,offline,target,back,draft,draftError,change,open,refresh,cache,options,usage,sidebar,toggleSidebar,host,connection,device}:Props){
  const {id:threadId,cwd}=target
  const history=useHistory(threadId,online,cache)
  const project=history.data?.project??target.project
  const [sheet,setSheet]=useState<'more'|'activity'|'model'|'add'|'commands'|'goal'|'servers'|'queue'|'photos'|''>('')
  const {id:shotId,shot,setShot}=useScreenshot()
  const [editor,setEditor]=useState<{file:File,replace?:number}>()
  const [activityId,setActivityId]=useState<string>()
  const [working,setWorking]=useState(false)
  const [progress,setProgress]=useState<number>()
  const sending=useRef<AbortController|undefined>(undefined)
  const [submitted,setSubmitted]=useState('')
  const [answering,setAnswering]=useState('')
  const [answerIssue,setAnswerIssue]=useState<{key:string,message:string}>()
  const [shown,setShown]=useState(140)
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
  useEffect(()=>()=>{mounted.current=false;sending.current?.abort()},[])
  useEffect(()=>{
    if(!online||!error.includes('辅助功能'))return
    let live=true,checking=false
    const recheck=async()=>{
      if(!live||document.hidden||checking)return
      checking=true
      try{
        const status=await client.request('accessibility',{},4000)
        if(live&&status.trusted)setError(current=>current===error?'':current)
      }catch{/* An older Mac can still accept a manual retry. */}
      finally{checking=false}
    }
    const timer=setInterval(recheck,5000)
    window.addEventListener('focus',recheck)
    document.addEventListener('visibilitychange',recheck)
    void recheck()
    return ()=>{live=false;clearInterval(timer);window.removeEventListener('focus',recheck);document.removeEventListener('visibilitychange',recheck)}
  },[online,error])
  const close=()=>setSheet('')
  const showActivity=(id?:string)=>{setActivityId(id);setSheet('activity')}
  const items=resolveQuestions(history.data?.items||[])
  const allGroups=displayItems(items)
  const groups=allGroups.slice(-shown)
  const hasLocal=groups.length<allGroups.length
  const older=history.data?.gaps?.at(-1)?.cursor??history.data?.cursor
  const waiting=items.find(i=>i.requestId&&i.answered===undefined)
  const phase=waiting?'waiting':history.data?.state||'idle'
  const status=waiting?.kind==='approval'?'approval':phase
  const active=running(phase)
  const remoteTurn=active&&!history.data?.turnId
  const queued=online&&history.synced?history.data?.queued??[]:[]
  const route=routeSend(mode,active,!!history.data?.canQueue,!!history.data?.canSteer||!remoteTurn,!!queued.length)
  const enqueue=route==='enqueue'
  const blocked=phase==='waiting'||!!threadId&&!history.synced
  const ready=!!(draft.text.trim()||draft.files.length)
  const models=options.value?.models||[]
  const current=active||!draft.model?history.data:draft
  const chosen=current?.model?models.find(m=>m.id===current.model):models.find(m=>m.isDefault)||models[0]
  const modelName=chosen?.name||current?.model
  const catalog=useQuery<Options>('options',online&&(sheet==='add'||sheet==='commands'||sheet==='servers'||!!draft.tool),0,45000,threadId,cwd)
  const tool=catalog.value?.tools?.find(t=>t.id===draft.tool)?.name||draft.toolName||draft.tool?.replace(/^\w+:\/\//,'')
  const quick=()=>setSheet('commands')
  const patch=(d:Partial<Draft>)=>change({...draft,...d})
  const saved=Object.entries(draft.replies||{})
  const acknowledged=([id,entry]:typeof saved[number])=>entry.requestId===submitted||
    items.some(i=>i.id===id&&i.answered!==undefined)
  useEffect(()=>{
    if(!draft.replies||!saved.some(acknowledged))return
    const rest=saved.filter(entry=>!acknowledged(entry))
    change({...draft,replies:rest.length?Object.fromEntries(rest):undefined},draft)
  },[draft,history.data,submitted])
  const saveAnswer=(i:Item,value:AnswerDraft)=>{
    const text=formatAnswerDraft(i.questions||[],value)
    patch({replies:{...draft.replies,[i.id]:{...value,text}}})
  }
  const ended=phase==='idle'||phase==='failed'||phase==='paused'
  const settled=history.synced&&!history.data?.cachedAt&&ended
  const [unconfirmed,setUnconfirmed]=useState('')
  useEffect(()=>{
    if(!settled||!answering){setUnconfirmed('');return}
    const timer=setTimeout(()=>setUnconfirmed(answering),1200)
    return ()=>clearTimeout(timer)
  },[settled,answering])
  const recover=settled?saved.find(entry=>entry[1].text&&!acknowledged(entry)&&
    (entry[1].requestId!==answering||unconfirmed===answering)):undefined
  const finishRecovery=(keep:boolean)=>{
    if(!recover)return
    const rest=saved.filter(([id])=>id!==recover[0])
    patch({text:keep?[draft.text,recover[1].text].filter(Boolean).join('\n'):draft.text,
      replies:rest.length?Object.fromEntries(rest):undefined})
    if(keep)text.current?.focus()
  }
  const edit=(text:string)=>{
    if(text==='/'&&!draft.text){quick();return}
    if(error)setError('')
    patch({text})
  }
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
  },[history.data,shown])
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
    const answerKey=method==='answer'?String(params.requestId):''
    if(answerKey){
      if(answerKey===answering||!items.some(i=>i.requestId===answerKey))return
      setAnswering(answerKey);setAnswerIssue(undefined)
    }else setWorking(true)
    setError('')
    if(method==='send'){
      pending.current={top:text.current!.getBoundingClientRect().top,lastUser:items.findLast(i=>i.kind==='user')?.id}
      follow.current=true
      animate(footer.current!.querySelector('.send'),[{scale:1},{scale:.954,offset:.34},{scale:1}],220)
    }
    try {
      const args={threadId:threadId||undefined,...params}
      let result=await client.request(method,args)
      if(method==='send'&&result.occupied){
        if(params.mode!=='follow')throw Error('请在 Mac 打开原对话并重试引导')
        result=await client.request('enqueue',args)
      }
      if(result.queued)pending.current=undefined
      if(method==='answer')setSubmitted(String(params.requestId))
      if(method==='queued')close()
      if(method==='send'||method==='enqueue'){
        change({...draft,text:'',files:[],tool:undefined,toolName:undefined,plan:undefined},draft)
        if(!threadId&&mounted.current&&window.history.state?.chat){
          open({...target,id:result.threadId,sentFrom:pending.current?.top,
            title:draft.text.trim().slice(0,48)||draft.files[0]?.name||'新对话'})
        }
      }
      follow.current=true
      refresh()
      void history.refresh()
    }catch(e){
      if(method==='send')pending.current=undefined
      if(answerKey)setAnswerIssue({key:answerKey,message:errorText(e)})
      else setError(errorText(e))
      if(method!=='stop')void history.refresh()
    }
    finally {
      if(answerKey)setAnswering(key=>key===answerKey?'':key)
      else setWorking(false)
    }
  }
  const send=async(queue=enqueue)=>{
    if(!ready||working||!online||blocked||!queue&&route==='unavailable')return
    setWorking(true);setError('')
    const transfer=new AbortController()
    sending.current=transfer
    try {
      const files=await uploadFiles(draft.files,setProgress,transfer.signal)
      sending.current=undefined
      setProgress(undefined)
      if(!mounted.current)return
      await run(queue?'enqueue':'send',{
        mode:queue||!active?'follow':'steer', text:draft.text.trim(), ...files, cwd:threadId?undefined:cwd,
        tool:draft.tool,...(queue?{}:{queueSupported:true,expectedTurnId:active?(history.data?.turnId??history.data?.steerTurnId):undefined}),
        ...(active||queue?{}:{model:draft.model,depth:draft.depth,fast:draft.fast,plan:draft.plan})
      })
    }catch(e){if(!transfer.signal.aborted)setError(errorText(e));setWorking(false);setProgress(undefined);sending.current=undefined}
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
  return <ThreadMedia thread={threadId} items={history.data?.items} online={online&&history.synced}>
    <div className="spread chatHead">
      {sidebar===undefined?<IconButton icon={ChevronLeft} label="返回对话" onClick={back} kind=""/>:
        <IconButton icon={sidebar?PanelLeftClose:PanelLeftOpen} label={sidebar?'收起侧边栏':'展开侧边栏'} onClick={toggleSidebar} kind=""/>}
      <button className="grow" onClick={()=>offline?device():showActivity()}>
        <span className="grow"><span className="chatTitle txt">{target.title}</span>
          <span className="crumb" aria-live="polite"><span className="txt">{project||'未归入项目'}</span>
            {history.data&&<><span>·</span><Status state={status}/>
              {(active||phase==='waiting')&&<Elapsed task={history.data} ticking={online&&!history.data.cachedAt}/>}</>}{offline?<CloudOff className="offlineMark" aria-label={connection}/>:<ChevronDown/>}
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
        {(hasLocal||older&&online)&&<button className="link wide" disabled={!hasLocal&&history.busy} onClick={()=>{
          follow.current=false
          anchor.current=feed.current?.scrollHeight||0
          if(hasLocal)setShown(n=>n+140)
          else void history.refresh(older)
        }}>{hasLocal?'查看更早的消息':history.data?.gaps?.length?'补齐中间的消息':'载入更早的消息'}</button>}
        {online&&history.error&&<Problem message={history.error} retry={()=>void history.refresh()} />}
        {threadId&&!history.data&&<div className="empty">{online?'正在同步…':'等待 Mac 同步'}</div>}
        {!threadId&&<div className="empty"><Folder/> {project||'未归入项目'}</div>}
        <div className="feedLog">
        {groups.map(group=>{
          const i=group[0]
          if(i.kind==='image'&&group.length>1)return <Gallery generated key={i.id} files={group.map(row=>({
            name:row.title||row.text,resource:row.resource,src:row.src,picture:'image/'+row.id}))}/>
          if(i.kind==='activity')return <div key={i.id} className="activityGroup">
            <button className="activity" onClick={()=>showActivity(i.id)}>
              <ListChecks/><span className="txt">{activityTitle(group)}</span><ChevronRight/>
            </button>
            <Gallery files={group.filter(row=>row.category==='image'&&row.resource)
              .map((row,n)=>({name:'图片 '+(n+1),resource:row.resource,picture:'view/'+row.id}))}/>
          </div>
          if(i.kind==='question'||i.kind==='approval')return <Prompt item={i} key={i.id} saved={draft.replies?.[i.id]} edit={entry=>saveAnswer(i,entry)}
            ended={ended} submitting={i.requestId===answering} disabled={!online||working||!history.synced||i.requestId===submitted}
            answer={a=>void run('answer',{requestId:i.requestId,...a})}/>
          return <Message item={i} key={i.id}/>
        })}
        {active&&!history.data?.cachedAt&&<div className="block">
          <button className="activity status" onClick={()=>showActivity()}><Status state={phase}/>{phase==='running'&&last?.title&&last.text==='执行中'&&<span className="txt">· {last.title}</span>}<ChevronRight/></button>
          {phase==='running'&&last?.kind==='activity'&&last.text==='执行中'&&last.detail&&<div className="code latest">
            <Code activity text={last.detail} language={last.category==='change'?'diff':last.category==='command'?'bash':''} resource={last.detailKey}/>
          </div>}
          {phase==='running'&&<div className="runningTrack" aria-hidden="true"/>}
        </div>}
        {(phase==='paused'||phase==='failed')&&history.data?.resumeTurnId&&!queued.length&&
          <button className="secondary resumeTask" disabled={working||blocked||!online}
            onClick={()=>void run('continueTask',{expectedTurnId:history.data?.resumeTurnId})}><Play/>继续任务</button>}
        {phase==='idle'&&!!items.length&&<button className="activity" onClick={()=>showActivity()}><Status state={phase}/><Elapsed task={history.data} ticking={false}/><ChevronRight/></button>}
        </div>
      </div>
      <div className="composerWrap" ref={footer}>
        {shot&&!working&&!sheet&&!editor&&<Screenshot file={shot} edit={()=>{setEditor({file:shot});setShot(undefined)}} close={()=>setShot(undefined)}/>}

        {jump&&<IconButton kind="round jump" label="回到最新消息" icon={ChevronDown} onClick={()=>moveTo(feed.current!.scrollHeight)}/>}
        {working&&progress!==undefined&&
          <div role="status" className="notice live"><span>上传附件 {progress}%</span><progress max="100" value={progress}/>
            <button className="link" onClick={()=>sending.current?.abort()}>取消</button></div>}
        {answerIssue&&items.some(i=>i.requestId===answerIssue.key)&&<Problem message={answerIssue.message}/>}
        {recover&&<div role="status" className="notice">
          <span>本轮已结束，回答未确认</span>
          <button className="link" disabled={working} onClick={()=>finishRecovery(true)}>放入草稿</button>
          <IconButton icon={X} label="丢弃未提交的回答" disabled={working} onClick={()=>finishRecovery(false)}/>
        </div>}
        {(error||draftError)&&<Problem message={error||draftError!}/>}
        <div className="composer">
          <input type="file" ref={fileInput} hidden multiple onChange={e=>addFiles(e.target.files)}/>
          {(draft.files.length>0||tool||draft.plan)&&<div className="picks">
            {draft.files.map((f,k)=><Attachment file={f} key={k} edit={()=>{if(!working)setEditor({file:f,replace:k})}} remove={()=>patch({files:draft.files.filter((_,i)=>i!==k)})}/>)}
            {draft.plan&&<button className="toolChip" onClick={()=>patch({plan:undefined})}><ClipboardList/>计划模式<X/></button>}
            {tool&&<button className="toolChip" onClick={()=>patch({tool:undefined,toolName:undefined})}><Command/><span className="txt">{tool}</span><X/></button>}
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
            {!!queued.length&&<button className="queueCount" aria-label={'发送队列 '+queued.length+' 条'} onClick={()=>setSheet('queue')}>
              <Clock3/>{queued.length}</button>}
            <div className="grow"/>
            <button className="model" onClick={()=>setSheet('model')} disabled={working} aria-label="模型、速度和思考深度">
              <span className="txt">{modelLabel(modelName||'模型')}</span>{current?.fast&&<Zap/>}{current?.depth&&<i>{normalizeDepth(current.depth)}</i>}<ChevronDown/>
            </button>
            {ready&&route==='unavailable'&&online&&history.synced&&history.data?.canQueue?
              <button className="link" disabled={blocked||working} onClick={()=>void send(true)}>改为跟随</button>:
              active&&!ready&&!remoteTurn?<IconButton kind="circle stop" icon={Square} label="停止执行" disabled={working||!online||blocked} onClick={stop}/>
              :<IconButton kind="circle send" icon={working?RefreshCw:route==='steer'?CornerDownRight:ArrowUp} label={enqueue?'跟随发送':active?'发送引导':'发送'} onClick={()=>void send()} disabled={!online||!ready||working||blocked||route==='unavailable'}/>}
          </div>
        </div>
      </div>
    </div>
    {sheet==='queue'&&<Sheet title="发送队列" close={close}>
      <div className="details">{!online||!history.synced?'等待同步':queued.length?queued.length+' 条消息待发送':'队列已清空'}</div>
      {!!queued.length&&<>
        {!active&&<Row icon={Play} title="立即发送首条" disabled={working||blocked}
          onClick={()=>void run('queued',{action:'start',token:queued[0]})}/>}
        <Row icon={X} title={queued.length>1?'撤回末条':'撤回'} disabled={working}
          onClick={()=>void run('queued',{action:'cancel',token:queued.at(-1)})}/>
      </>}
    </Sheet>}
    {sheet==='photos'&&<PhotoPicker close={close} add={addFiles} shot={shot}/>}
    {editor&&<PhotoEditor file={editor.file} label={editor.replace==null?'加入草稿':'完成'} close={()=>setEditor(undefined)}
      save={file=>{
        addFiles([file],editor.replace)
        setEditor(undefined)
      }}/>}
    {(sheet==='add'||sheet==='commands')&&<ToolMenu commands={sheet==='commands'} draft={draft} patch={patch} close={close}
      catalog={catalog} active={active} model={modelName} fast={current?.fast} canFast={chosen?.fast} threadId={threadId}
      action={key=>{
        if(key==='files')pick('')
        else if(key==='draw'){close();void newSketch().then(file=>setEditor({file})).catch(e=>setError(errorText(e)))}
        else if(key==='activity')showActivity()
        else if(key==='usage'){close();usage()}
        else if(key==='fast'){patch({model:chosen?.id,fast:!current?.fast,depth:current?.depth});close()}
        else setSheet(key)
      }}/>}
    {sheet==='servers'&&<ServerMenu close={close} catalog={catalog} choose={tool=>{patch({tool:tool.id,toolName:tool.name});close()}}/>}
    {sheet==='goal'&&<GoalMenu threadId={threadId} close={close}/>}
    {sheet==='model'&&<Sheet title="模型与思考" close={close}>
      {active&&<div className="details">当前任务结束后可更改模型</div>}
      {options.error&&<Problem message={options.error} retry={()=>void options.run()}/>}
      {!models.length&&!options.error&&<div className="details">{options.busy?'正在读取…':'使用 Mac 当前设置'}</div>}
      {!!models.length&&<ModelChooser models={models} chosen={chosen} depth={current?.depth} fast={current?.fast}
        disabled={active} update={patch}/>}
    </Sheet>}
    {sheet==='more'&&<Sheet title={target.title} close={close}>
      <Row icon={Command} title="快捷指令" onClick={quick}/>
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
