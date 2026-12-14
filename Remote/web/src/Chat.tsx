import {useEffect,useLayoutEffect,useRef,useState} from 'react'
import {ChartNoAxesColumn,ArrowUp,Clock3,CloudOff,ClipboardList,PanelLeftClose,PanelLeftOpen,ChevronDown,ChevronLeft,ChevronRight,Command,CornerDownRight,Ellipsis,Folder,Layers,ListChecks,Paperclip,Plus,Play,RefreshCw,Square,SquarePen,X,Zap} from 'lucide-react'
import {SessionUsage} from './SessionUsage'
import {ToolMenu,GoalMenu,newSketch} from './ToolMenu'
import {client} from './transport'
import {type Draft,type Options,type HistoryCache,type Item,running,useHistory,useQuery} from './data'
import {Status,type Selection, newSelection} from './Conversations'
import {Activity,activityTitle,normalizeDepth} from './Activity'
import {Code} from './Code'
import {animate,reducedMotion} from './motion'
import {Gallery, ThreadMedia} from './Media'
import {resolveQuestions,formatAnswerDraft,acknowledgedAnswer,type AnswerDraft} from './questions'
import {Message, Prompt} from './Items'
import {Elapsed} from './Elapsed'
import {actionRoute,taskChanged,type SendMode} from './sendMode'
import {useDelivery,type ChangeDraft} from './useDelivery'
import {DeliveryStatus,MessageQueue} from './SendControls'
import {StructuredText} from './StructuredText'
import {IconButton, Problem, Row, Sheet, errorText} from './ui'

import {canApplyModel,confirmedSelection,preselectModel,type Selection as ModelChoice} from './modelOptions'
import {ModelChooser,modelLabel,composerModel} from './ModelChooser'
import {PhotoEditor,photoTypes,useFileURL} from './PhotoEditor'
import {PhotoPicker,Screenshot,useScreenshot} from './PhotoPicker'
import {keepPhotos,recentPhotos} from './recentPhotos'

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

// Restoring height after a fold can leave the selection below the new viewport.
function revealCaret(field:HTMLTextAreaElement){
  if(field.scrollHeight<=field.clientHeight)return
  const caret=field.selectionDirection==='backward'?field.selectionStart:field.selectionEnd
  if(caret===field.value.length){field.scrollTop=field.scrollHeight;return}
  // The native textarea includes Android's font scale in its line wrapping.
  const mirror=field.cloneNode(false) as HTMLTextAreaElement
  Object.assign(mirror.style,{
    position:'absolute',visibility:'hidden',pointerEvents:'none',top:'0',left:'0',
    width:field.clientWidth+'px',height:'0',minHeight:'0',paddingBlock:'0'
  })
  mirror.rows=1
  mirror.value=' '
  field.after(mirror)
  const line=mirror.scrollHeight
  mirror.value=field.value.slice(0,caret)+'\u200b'
  const bottom=mirror.scrollHeight
  mirror.remove()
  const style=getComputedStyle(field)
  const room=field.clientHeight-parseFloat(style.paddingTop)-parseFloat(style.paddingBottom)
  const visibleLines=Math.max(1,Math.floor((room+1)/line))
  field.scrollTop=Math.max(0,bottom-line*visibleLines)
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

type Props={mode:SendMode,online:boolean,offline:boolean, target:Selection, back:()=>void, draft:Draft, draftError?:string, change:ChangeDraft, open:(s:Selection)=>void, refresh:()=>void,
  usage:()=>void,sessionUsage?:boolean,sidebar?:boolean,toggleSidebar:()=>void,host:string, connection:string, device:()=>void, cache:HistoryCache, accounts:()=>void}
export function Chat({mode,online,offline,target,back,draft,draftError,change,open,refresh,cache,accounts,usage,sessionUsage,sidebar,toggleSidebar,host,connection,device}:Props){
  const {id:threadId,cwd}=target
  const history=useHistory(threadId,online,cache)
  const project=history.data?.project??target.project
  const [sheet,setSheet]=useState<'more'|'session'|'activity'|'model'|'add'|'commands'|'goal'|'queue'|'photos'|''>('')
  const {id:shotId,shot,setShot}=useScreenshot()
  const [editor,setEditor]=useState<{file:File,replace?:number}>()
  const [activityId,setActivityId]=useState<string>()
  const [acting,setWorking]=useState(false)
  const [switching,setSwitching]=useState(false)
  const [switchError,setSwitchError]=useState('')
  const working=acting||switching
  const options=useQuery<Options>('models',online&&!switching,5000,0,threadId,cwd)
  useEffect(()=>{
    if(sheet==='model'&&online&&!options.busy)void options.run()
  },[sheet,online,options.run])
  const [sendMode,setSendMode]=useState<SendMode>(mode)
  const [submitted,setSubmitted]=useState('')
  const [answering,setAnswering]=useState('')
  const activeAnswer=useRef('')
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
  const lastPrompt=useRef<string|undefined>(undefined)
  const textResize=useRef<Animation|undefined>(undefined)
  const didLayout=useRef(false)
  const [jump,setJump]=useState(false)
  const [visiblePrompt,setVisiblePrompt]=useState('')
  const mounted=useRef(true)
  useEffect(()=>()=>{mounted.current=false},[])
  const inactiveSession=!threadId&&options.value?.sessionInactive
  useEffect(()=>{
    if(!online||(!inactiveSession&&!error.includes('辅助功能')))return
    let live=true,checking=false
    const recheck=async()=>{
      if(!live||document.hidden||checking)return
      checking=true
      try{
        const status=await client.request('accessibility',{},4000)
        if(!live)return
        if(inactiveSession&&status.sessionActive)await options.run()
        else if(status.trusted&&error.includes('辅助功能'))setError(current=>current===error?'':current)
      }catch{/* An older Mac can still accept a manual retry. */}
      finally{checking=false}
    }
    const timer=setInterval(recheck,5000)
    window.addEventListener('focus',recheck)
    document.addEventListener('visibilitychange',recheck)
    void recheck()
    return ()=>{live=false;clearInterval(timer);window.removeEventListener('focus',recheck);document.removeEventListener('visibilitychange',recheck)}
  },[online,error,inactiveSession,options.run])
  const close=()=>setSheet('')
  const showActivity=(id?:string)=>{setActivityId(id);setSheet('activity')}
  const items=resolveQuestions(history.data?.items||[])
  const allGroups=displayItems(items)
  const groups=allGroups.slice(-shown)
  const hasLocal=groups.length<allGroups.length
  const older=history.data?.gaps?.at(-1)?.cursor??history.data?.cursor
  const actions=history.actions
  const task=actions??history.data
  const waiting=history.synced?items.find(i=>i.requestId&&i.answered===undefined):undefined
  const phase=waiting?'waiting':task?.state??target.state??'idle'
  const modelBusy=task?task.modelBusy:target.modelBusy
  const status=waiting?.kind==='approval'?'approval':phase
  const active=running(phase)
  const expectedTurnId=actions?.turnId??actions?.steerTurnId
  const canStop=active&&!!expectedTurnId&&(actions?.canStop??!!actions?.turnId)
  const queued=online&&history.synced?history.data?.queued??[]:[]
  const route=actionRoute(sendMode,active,actions)
  const enqueue=route==='enqueue'||active&&sendMode==='follow'
  const accountBlocked=threadId?actions?.accountBlocked:options.value?.accountBlocked
  const reason=online?(!client.desktopOnly?'请先将 Mac 上的 Switchly 更新至 0.30.0 或更高版本':
    (threadId?actions?.blockedReason:options.value?.blockedReason)):''
  // An earlier failed attempt must not mask the current desktop status.
  useEffect(()=>{if(reason)setError('')},[reason])
  const blocked=phase==='waiting'||!!threadId&&!actions||!!reason
  const ready=!!(draft.text.trim()||draft.files.length)
  const needsReply=ready&&phase==='waiting'&&!reason&&!error&&!draft.outgoing
  const models=options.value?.models||[]
  const inTurn=active||phase==='waiting'
  const desktop=online&&!options.error?options.value?.selection:undefined
  const current=composerModel(draft,task,models,inTurn,desktop)
  const chosen=models.find(m=>m.id===current.model)
  const modelName=chosen?.name||current.model
  const nextChoice=inTurn&&draft.model?composerModel(draft,task,models,false):current
  const nextModel=models.find(m=>m.id===nextChoice.model)
  const source=inTurn?'本轮':desktop?.source==='recent'?'最近使用':desktop?.source==='desktop'?'Mac 窗口':
    desktop?'Mac 当前':task?.model?'上次使用':''
  const reference=inTurn?task:desktop??task
  const referenceLabel=reference?.model&&modelLabel(models.find(m=>m.id===reference.model)?.name||reference.model)
  const canApply=(!threadId||!!actions)&&canApplyModel(options.value,desktop,inTurn,draft)
  const catalog=useQuery<Options>('options',online&&(sheet==='add'||sheet==='commands'||!!draft.tool),0,45000,threadId,cwd)
  const tool=catalog.value?.tools?.find(t=>t.id===draft.tool)?.name||draft.toolName||draft.tool?.replace(/^\w+:\/\//,'')
  const quick=()=>setSheet('commands')
  const patch=(d:Partial<Draft>)=>change(prev=>({...prev,...d}))
  const inheritModel=()=>{
    setSwitchError('')
    patch({model:undefined,depth:undefined,fast:undefined})
  }
  const switchModel=(choice:ModelChoice)=>{
    if(working||!online||!choice.model||!options.value||draft.outgoing)return
    setSwitchError('')
    patch(preselectModel(draft,choice))
  }
  const applyModel=async()=>{
    const config=options.value
    if(!canApply||!config||working||!online||draft.outgoing)return
    const pending={model:draft.model,depth:draft.depth,fast:draft.fast}
    setSwitchError('')
    setSwitching(true)
    try{
      const result=await client.request('setModel',{
        ...(threadId?{threadId,lastTurnId:actions?.lastTurnId}:{cwd}),...pending
      },15000)
      if(!mounted.current)return
      const selection=confirmedSelection(pending,result)
      if(selection){
        options.accept({...config,selection})
        inheritModel()
      }else setSwitchError('Mac 未切换，已保留手机预选')
    }catch(e){
      if(mounted.current)setSwitchError(errorText(e))
    }finally{
      if(mounted.current)setSwitching(false)
    }
  }
  const saved=Object.entries(draft.replies||{})
  const acknowledged=([id,entry]:typeof saved[number])=>acknowledgedAnswer(items,id,entry,submitted)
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
  useLayoutEffect(()=>{
    const id=waiting?.requestId
    const root=feed.current
    const card=root?.querySelector('.question:not(.previous)')
    if(!id||!root||!card||typeof IntersectionObserver==='undefined')return
    const observer=new IntersectionObserver(([entry])=>setVisiblePrompt(entry.isIntersecting?id:''),{root})
    observer.observe(card)
    return ()=>observer.disconnect()
  },[waiting?.requestId,shown])
  const scrollEnd=()=>{const el=feed.current;if(el){el.scrollTop=el.scrollHeight;follow.current=true;setJump(false)}}
  const fitText=(ta:HTMLTextAreaElement)=>{
    textResize.current?.cancel()
    ta.style.height='auto'
    ta.style.height=ta.scrollHeight+'px'
  }
  useLayoutEffect(()=>{
    const ta=text.current!
    const oldHeight=ta.offsetHeight
    fitText(ta)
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
    const newPrompt=waiting?.requestId&&lastPrompt.current!==waiting.requestId
    if(waiting?.requestId)lastPrompt.current=waiting.requestId
    if(anchor.current){el.scrollTop+=el.scrollHeight-anchor.current;anchor.current=0;return}
    if(!follow.current||el.contains(document.activeElement)&&document.activeElement?.matches('textarea,input')){
      pending.current=undefined;return
    }
    if(newPrompt){
      const card=el.querySelector('.question:not(.previous)')?.getBoundingClientRect()
      if(card&&card.height>el.clientHeight-24){
        follow.current=false
        pending.current=undefined
        el.scrollTop+=card.top-el.getBoundingClientRect().top-12
        return
      }
    }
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
  },[history.data,shown,waiting?.requestId])
  useLayoutEffect(()=>{
    const el=feed.current!
    const bar=footer.current!
    const ta=text.current!
    let width=ta.clientWidth,paneHeight=el.clientHeight
    let footerHeight=-1,frame=0
    const resize=()=>{
      frame=0
      const resized=width!==ta.clientWidth||paneHeight!==el.clientHeight
      paneHeight=el.clientHeight
      if(width!==ta.clientWidth){
        width=ta.clientWidth
        fitText(ta)
      }
      const height=bar.offsetHeight
      if(height!==footerHeight){
        footerHeight=height
        el.style.setProperty('--footer-height',height+'px')
      }
      const focused=document.activeElement
      if(resized&&focused===ta)revealCaret(ta)
      const inFeed=el.contains(focused)
      if(follow.current&&!inFeed){scrollEnd();return}
      const replying=bar.parentElement?.classList.contains('withPrompt')
      const typing=inFeed&&focused?.matches('textarea,input')
      if(!replying&&!typing)return
      const pane=el.getBoundingClientRect()
      const prompt=replying?el.querySelector('.question:not(.previous)'):null
      const card=prompt?.getBoundingClientRect()
      // After a fold or keyboard resize, show the whole question when it fits.
      // For a tall card, keep its focused field or option within reach.
      if(card&&card.height<=pane.height-12&&
        (prompt?.contains(focused)||card.top<pane.bottom&&card.bottom>pane.top)){
        if(card.bottom>pane.bottom-6)el.scrollTop+=card.bottom-pane.bottom+6
        else if(card.top<pane.top+6)el.scrollTop+=card.top-pane.top-6
      }else if(focused&&(typing||prompt?.contains(focused))){
        const box=focused.getBoundingClientRect()
        const space=pane.height-(replying?0:height)
        const after=typing?Math.max(6,Math.min(68,space-box.height-12)):6
        const bottom=pane.top+space-after
        if(box.bottom>bottom)el.scrollTop+=box.bottom-bottom
        else if(box.top<pane.top+6)el.scrollTop+=box.top-pane.top-6
      }
    }
    resize()
    const observer=new ResizeObserver(()=>{if(!frame)frame=requestAnimationFrame(resize)})
    observer.observe(el,{box:'border-box'})
    observer.observe(bar,{box:'border-box'})
    return ()=>{observer.disconnect();cancelAnimationFrame(frame)}
  },[])

  const run=async(method:string,params:Record<string,unknown>)=>{
    if(working)return
    const answerKey=method==='answer'?String(params.requestId):''
    if(answerKey){
      if(activeAnswer.current||submitted===answerKey||!items.some(i=>i.requestId===answerKey&&i.answered===undefined))return
      activeAnswer.current=answerKey
      setAnswering(answerKey);setAnswerIssue(undefined)
    }else setWorking(true)
    setError('')
    try {
      await client.request(method,{threadId:threadId||undefined,...params})
      if(method==='answer')setSubmitted(String(params.requestId))
      if(method==='queued')close()
      follow.current=true
      refresh()
      void history.refresh()
    }catch(e){
      if(answerKey)setAnswerIssue({key:answerKey,message:errorText(e)})
      else setError(errorText(e))
      void history.refresh()
    }
    finally {
      if(answerKey){
        activeAnswer.current=''
        setAnswering('')
      }
      else setWorking(false)
    }
  }
  const photoDevice=client.local
  const delivery=useDelivery({draft,change,online,threadId,history:actions?{...actions,items}:history.data,
    received:(message,id,inQueue)=>{
      if(!inQueue&&photoDevice===client.local)keepPhotos(photoDevice,id,message.id,message.files)
      if(!mounted.current)return
      if(inQueue)pending.current=undefined
      if(!threadId&&window.history.state?.chat){
        open({...target,id,sentFrom:pending.current?.top,
          title:message.text.trim().slice(0,48)||message.files[0]?.name||'新对话'})
      }
      if(threadId){
        // Fetch the new turn's controls before the transcript and conversation list.
        void history.syncActions()
        void history.refresh(undefined,true)
      }
      refresh()
    },
    failed:issue=>{
      pending.current=undefined
      setError(issue)
      if(threadId)void history.refresh()
      else if(online)void options.run()
    }
  })
  const sync=()=>{void history.syncActions();void history.refresh()}
  const send=async()=>{
    if(!ready||working||draft.outgoing||!online||phase==='waiting'||reason)return
    setError('')
    let live=actions
    if(threadId&&(!live||route==='unavailable')){
      setWorking(true)
      live=await history.syncActions()
      if(!mounted.current)return
      setWorking(false)
      if(!live){void history.refresh();setError('等待 Mac 同步任务，请稍后再发送');return}
      if(live.state==='waiting'){void history.refresh();setError('请先处理当前提问或审批');return}
      if(active!==running(live.state)||taskChanged(task??target,live)){
        void history.refresh()
        setError('原任务已更新，请核对后再发送')
        return
      }
    }
    if(live?.blockedReason)return
    const next=actionRoute(sendMode,active,live)
    if(next==='unavailable'){
      void history.refresh()
      setError(sendMode==='steer'?'当前任务暂时无法引导，可切换到跟随':'当前任务暂时无法排队')
      return
    }
    const selected=composerModel(draft,live,models,active)
    pending.current=next==='enqueue'?undefined:{top:text.current!.getBoundingClientRect().top,lastUser:items.findLast(i=>i.kind==='user')?.id}
    follow.current=true
    animate(footer.current!.querySelector('.send'),[{scale:1},{scale:.954,offset:.34},{scale:1}],220)
    void delivery.submit(next,{
      mode:next==='steer'?'steer':'follow',cwd:threadId?undefined:cwd,
      expectedTurnId:active?live?.turnId??live?.steerTurnId:undefined,lastTurnId:live?.lastTurnId,
      ...(next==='send'&&draft.model&&{model:selected.model,depth:draft.depth==='disabled'?undefined:draft.depth,fast:draft.fast}),
      plan:draft.plan
    })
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
  const stop=()=>void run('stop',{turnId:expectedTurnId})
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
            {(task||target.state)&&<><span>·</span><Status state={status} modelBusy={modelBusy}/>
              {(active||phase==='waiting')&&<Elapsed task={task??target} ticking={!!actions}/>}</>}{offline?<CloudOff className="offlineMark" aria-label={connection}/>:<ChevronDown/>}
          </span>
        </span>
      </button>
      <IconButton icon={Ellipsis} label="对话选项" onClick={()=>setSheet('more')} kind=""/>
    </div>
    <div className={waiting||needsReply?'chatBody withPrompt':'chatBody'} data-shot={working?undefined:shotId}>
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
        {online&&history.error&&actions&&<Problem message={history.error} retry={sync} />}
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
          return <Message item={i} key={i.id} localPhotos={recentPhotos(photoDevice,threadId,i)}/>
        })}
        {active&&!history.data?.cachedAt&&<div className="block">
          <button className="activity status" onClick={()=>showActivity()}><Status state={phase} modelBusy={modelBusy}/>{phase==='running'&&last?.title&&last.text==='执行中'&&<span className="txt">· {last.title}</span>}<ChevronRight/></button>
          {phase==='running'&&last?.kind==='activity'&&last.text==='执行中'&&last.detail&&<div className="code latest">
            <Code activity text={last.detail} language={last.category==='change'?'diff':last.category==='command'?'bash':''} resource={last.detailKey}/>
          </div>}
          {phase==='running'&&<div className="runningTrack" aria-hidden="true"/>}
        </div>}
        {(phase==='paused'||phase==='failed')&&history.synced&&history.data?.resumeTurnId&&!queued.length&&
          <button className="secondary resumeTask" disabled={working||blocked||!online}
            onClick={()=>void run('continueTask',{expectedTurnId:history.data?.resumeTurnId})}><Play/>继续任务</button>}
        {phase==='idle'&&!!items.length&&<button className="activity" onClick={()=>showActivity()}><Status state={phase}/><Elapsed task={history.data} ticking={false}/><ChevronRight/></button>}
        </div>
      </div>
      <div className="composerWrap" ref={footer}>
        {shot&&!working&&!sheet&&!editor&&<Screenshot file={shot} edit={()=>{setEditor({file:shot});setShot(undefined)}} close={()=>setShot(undefined)}/>}

        {jump&&!needsReply&&(!waiting||visiblePrompt!==waiting.requestId)&&<IconButton kind="round jump" label={waiting?'查看提问':'回到最新消息'} icon={ChevronDown}
          onClick={waiting?reply:()=>moveTo(feed.current!.scrollHeight)}/>}
        {draft.outgoing&&<DeliveryStatus key={draft.outgoing.id} draft={draft} delivery={delivery} change={change}
          check={online?()=>{delivery.check();void history.refresh();refresh()}:undefined}/>}
        {answerIssue&&items.some(i=>i.requestId===answerIssue.key)&&<Problem message={answerIssue.message}/>}
        {recover&&<div role="status" className="notice">
          <span>{items.some(i=>i.kind==='question'&&i.id===recover[0]&&i.answered===undefined)?'这条回答未确认':'先前的回答草稿'}</span>
          <button className="link" disabled={working} onClick={()=>finishRecovery(true)}>放入草稿</button>
          <IconButton icon={X} label="丢弃未提交的回答" disabled={working} onClick={()=>finishRecovery(false)}/>
        </div>}
        {reason&&!draft.outgoing&&<Problem message={reason} action={accountBlocked?'查看账号':'重试'} retry={accountBlocked?accounts:threadId?sync:()=>void options.run()}/>}
        {switchError&&sheet!=='model'&&<Problem message={switchError} action="查看" retry={()=>setSheet('model')}/>}
        {online&&threadId&&!actions&&!reason&&!error&&!draft.outgoing&&(history.data||history.error||ready)&&
          (history.error?<Problem message={history.error} retry={sync}/>:<div role="status" className="notice live">正在同步任务…</div>)}
        {error&&!reason&&<Problem message={error} retry={online&&!!threadId&&!actions?sync:undefined}/>}
        {needsReply&&<div role="status" className="notice replyNotice">
          <span>{waiting?.kind==='approval'?'请先在 Mac 处理审批':'请先回答当前问题'}</span>
          {waiting&&<button className="link" onClick={reply}>查看</button>}
        </div>}
        {draftError&&<Problem message={draftError}/>}
        <div className="composer">
          <input type="file" ref={fileInput} hidden multiple onChange={e=>addFiles(e.target.files)}/>
          {!!queued.length&&<button className="queueCount" aria-label={'发送队列 '+queued.length+' 条'} onClick={()=>{setError('');setSheet('queue')}}>
            <Clock3/>{queued.length} 条待发送<span className="txt grow">{history.data?.queueItems?.find(item=>item.token===queued[0])?.text}</span>
            <ChevronRight/></button>}
          {(draft.files.length>0||tool||draft.plan)&&<div className="picks">
            {draft.files.map((f,k)=><Attachment file={f} key={k} edit={()=>{if(!working)setEditor({file:f,replace:k})}} remove={()=>patch({files:draft.files.filter((_,i)=>i!==k)})}/>)}
            {draft.plan&&<button className="toolChip" onClick={()=>patch({plan:undefined})}><ClipboardList/>计划模式<X/></button>}
            {tool&&<button className="toolChip" onClick={()=>patch({tool:undefined,toolName:undefined})}><Command/><span className="txt">{tool}</span><X/></button>}
          </div>}
          <StructuredText inputRef={text} rows={1} value={draft.text} aria-label="消息" edit={edit}
            onPaste={e=>{
              const images=Array.from(e.clipboardData.files).filter(f=>f.type.startsWith('image/'))
              if(images.length){e.preventDefault();addFiles(images)}
            }}
            placeholder={!online?'写下草稿…':draft.outgoing?'写下一条消息…':enqueue?'跟随当前任务…':route==='unavailable'?'写下草稿…':phase==='waiting'?'补充消息…':active?'引导当前任务…':'和 ChatGPT 对话…'}
            onKeyDown={e=>{if(e.key==='Enter'&&(e.metaKey||e.ctrlKey)&&!e.nativeEvent.isComposing){e.preventDefault();void send()}}}/>
          <div className="tools">
            <IconButton icon={Plus} label="附件与快捷指令" disabled={working} onClick={()=>setSheet('add')}/>
            {active&&<div className="seg sendModes" role="group" aria-label="发送方式">
              <button aria-pressed={sendMode==='follow'} className={sendMode==='follow'?'sel':''} disabled={working}
                onClick={()=>{setSendMode('follow');setError('')}}>跟随</button>
              <button aria-pressed={sendMode==='steer'} className={sendMode==='steer'?'sel':''} disabled={working}
                onClick={()=>{setSendMode('steer');setError('')}}>引导</button>
            </div>}
            <div className="grow"/>
            <button className="model" onClick={()=>setSheet('model')} disabled={working} aria-label="模型、速度和思考深度">
              {!switching&&!inTurn&&(draft.model?<small>预选</small>:
                (desktop?.source==='recent'||!desktop&&current.model)&&<small>上次</small>)}
              <span className="txt">{switching?'正在切换…':modelName?modelLabel(modelName):options.busy?'正在同步…':'模型与思考'}</span>
              {!switching&&modelName&&current.fast&&<Zap/>}{!switching&&current.depth&&<i>{normalizeDepth(current.depth)}</i>}<ChevronDown/>
            </button>
            {canStop&&!ready&&!draft.outgoing?<IconButton kind="circle stop" icon={Square} label="停止执行" disabled={working||!online} onClick={stop}/>
              :<IconButton kind="circle send" icon={active&&!enqueue?CornerDownRight:ArrowUp} label={enqueue?'跟随发送':active?'发送引导':'发送'} onClick={send} disabled={!online||!ready||working||phase==='waiting'||!!reason||!!draft.outgoing}/>}
          </div>
        </div>
      </div>
    </div>
    {sheet==='queue'&&<MessageQueue close={close} queued={queued} items={history.data?.queueItems}
      synced={online&&history.synced} active={active} expectedTurnId={expectedTurnId} working={working} blocked={blocked}
      error={error} run={params=>void run('queued',params)}/>}
    {sheet==='photos'&&<PhotoPicker close={close} add={addFiles} shot={shot}/>}
    {editor&&<PhotoEditor file={editor.file} label={editor.replace==null?'加入草稿':'完成'} close={()=>setEditor(undefined)}
      save={file=>{
        addFiles([file],editor.replace)
        setEditor(undefined)
      }}/>}
    {(sheet==='add'||sheet==='commands')&&<ToolMenu commands={sheet==='commands'} draft={draft} patch={patch} close={close}
      catalog={catalog} active={active} model={nextModel?.name||modelName} fast={nextChoice.fast} canFast={nextModel?.fast} threadId={threadId}
      action={key=>{
        if(key==='files')pick('')
        else if(key==='draw'){close();void newSketch().then(file=>setEditor({file})).catch(e=>setError(errorText(e)))}
        else if(key==='activity')showActivity()
        else if(key==='usage'){close();usage()}
        else if(key==='fast'){switchModel({model:nextModel?.id,fast:!nextChoice.fast,depth:nextChoice.depth});close()}
        else setSheet(key)
      }}/>}
    {sheet==='goal'&&<GoalMenu threadId={threadId} close={close}/>}
    {sheet==='model'&&<Sheet title="模型与思考" close={close}>
      {referenceLabel&&<div className="modelSource" aria-live="polite">
        <span>{source}</span>
        <strong>{referenceLabel}{reference?.depth&&' · '+normalizeDepth(reference.depth)}{reference?.fast&&' · 快速'}</strong>
      </div>}
      {draft.model&&<div className="modelSource preselected" aria-live="polite">
        <span>手机预选</span>
        <strong>{modelLabel(nextModel?.name||draft.model)}{nextChoice.depth&&' · '+normalizeDepth(nextChoice.depth)}{nextChoice.fast&&' · 快速'}</strong>
        <button className="link" disabled={working||!!draft.outgoing} onClick={inheritModel}>取消预选</button>
      </div>}
      {inTurn?<div className="details">跟随和引导沿用本轮设置。预选仅用于下一轮。</div>:
        draft.model&&<div className="modelApply">
          <span className="details">普通发送时会尝试切换，未确认则保留草稿。</span>
          {canApply&&<button className="link" disabled={working||!!draft.outgoing} onClick={applyModel}>
            {switching?'正在核对…':'应用到 Mac'}</button>}
        </div>}
      {switchError&&<Problem message={switchError} action="重新同步" retry={()=>{setSwitchError('');void options.run()}}/>}
      {options.error&&<Problem message={options.error} retry={()=>void options.run()}/>}
      {!models.length&&!options.error&&<div className="details">{options.busy?'正在读取…':'使用 Mac 当前设置'}</div>}
      {!!models.length&&<ModelChooser models={models} chosen={nextModel} depth={nextChoice.depth} fast={nextChoice.fast}
        disabled={!online||working||!!draft.outgoing} update={switchModel}/>}
    </Sheet>}
    {sheet==='more'&&<Sheet title={target.title} close={close}>
      <Row icon={Command} title="快捷指令" onClick={quick}/>
      {threadId&&<Row icon={ChartNoAxesColumn} title="查看本会话用量" onClick={()=>setSheet('session')}/>}
      <Row icon={ListChecks} title="活动详情" onClick={()=>showActivity()}/>
      <Row icon={Layers} title="模型与思考" desc={modelName} onClick={()=>setSheet('model')}/>
      {canStop&&<Row icon={Square} title="停止执行" disabled={!online||working} onClick={()=>{close();stop()}}/>}
      <Row icon={SquarePen} title="新建对话" desc={project||'未归入项目'} onClick={()=>{close();open(newSelection(project,cwd))}}/>
      {threadId&&<Row icon={RefreshCw} title="同步最新消息" onClick={()=>{close();sync()}}/>}
    </Sheet>}
    {sheet==='session'&&threadId&&<Sheet title="会话用量" close={close}>
      <SessionUsage online={online} thread={threadId} supported={sessionUsage}/>
    </Sheet>}
    {sheet==='activity'&&<Activity state={status} target={target} history={task} models={models}
      logs={activityId?groups.find(group=>group.some(item=>item.id===activityId))??logs:logs}
      host={host} connection={connection} device={device} close={close}
      stop={canStop&&!working&&online&&!blocked?stop:undefined} reply={phase==='waiting'?reply:undefined}/>}
  </ThreadMedia>
}
