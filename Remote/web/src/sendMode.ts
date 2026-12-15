import type {Draft,History,Phase} from './data'

export type SendMode='follow'|'steer'

export function routeSend(mode:SendMode, active:boolean, canQueue:boolean, canSteer:boolean, pending:boolean){
  if(!active)return canQueue&&pending?'enqueue':'send'
  if(mode==='follow')return canQueue?'enqueue':'unavailable'
  return canSteer?'steer':'unavailable'
}

export function actionRoute(mode:SendMode,active:boolean,live?:History){
  if(live?.blockedReason||active&&live?.modelBusy)return 'unavailable'
  const turn=live?.turnId??live?.steerTurnId
  if(active&&mode==='follow'&&(!turn||!live?.followQueue))return 'unavailable'
  if(!active&&live?.queued?.length)return 'unavailable'
  return routeSend(mode,active,!!live?.canQueue,!!turn&&!!(live?.canSteer??live?.turnId),!!live?.queued?.length)
}

export function taskChanged(before:{startedAt?:number,turnId?:string,steerTurnId?:string,state?:Phase}|undefined,after:History){
  if(!before)return false
  const turn=before.turnId??before.steerTurnId
  if(turn)return turn!==(after.turnId??after.steerTurnId)
  return before.startedAt!=null&&after.startedAt!=null&&before.startedAt!==after.startedAt
}

type Route=Exclude<ReturnType<typeof routeSend>,'unavailable'>
export type Outgoing=Pick<Draft,'text'|'files'|'tool'|'toolName'|'plan'|'model'|'depth'|'fast'> & {
  id:string,route:Route,state:'upload'|'sending'|'uncertain'|'failed',issue?:string,relinked?:boolean,checkingSince?:number
}

export function confirmationTime(sent:Outgoing|undefined,now=Date.now()){
  if(sent?.state!=='uncertain'||sent.relinked||!sent.checkingSince||sent.issue?.includes('仍在 Mac 输入框'))return 0
  return Math.max(0,Math.min(5000,sent.checkingSince+5000-now))
}

// A new chat has no bound thread yet. Only its request response or status lookup can choose that thread.
export function confirmedReceipt(threadId:string,sent:Pick<Outgoing,'id'|'state'|'route'|'relinked'>,event:Record<string,unknown>){
  if(!threadId||event.event!=='thread'||event.threadId!==threadId||sent.relinked||
     !sent.id||event.confirmedClientMessageId!==sent.id||
     (sent.state!=='sending'&&sent.state!=='uncertain'))return
  const queued=event.confirmedQueueToken
  if(queued===undefined)return {threadId}
  if(sent.route==='enqueue'&&typeof queued==='string'&&queued)return {threadId,queued}
}

export function beginSend(draft:Draft,id:string,route:Route):Draft{
  const {text,files,tool,toolName,plan,model,depth,fast}=draft
  return {text:'',files:[],model,depth,fast,replies:draft.replies,
    outgoing:{id,route,state:files.length?'upload':'sending',text,files,tool,toolName,plan,model,depth,fast}}
}

export function updateSend(draft:Draft,id:string,patch?:Partial<Outgoing>):Draft{
  if(draft.outgoing?.id!==id)return draft
  const sent=draft.outgoing
  if(!patch&&sent.route==='send'&&sent.model&&sent.model===draft.model&&sent.depth===draft.depth&&sent.fast===draft.fast){
    return {...draft,outgoing:undefined,model:undefined,depth:undefined,fast:undefined}
  }
  return {...draft,outgoing:patch?{...sent,...patch}:undefined}
}

export function restoreSend(draft:Draft):Draft{
  const sent=draft.outgoing!
  return {...draft,outgoing:undefined,text:[sent.text,draft.text].filter(Boolean).join('\n'),
    files:[...sent.files,...draft.files],tool:draft.tool||sent.tool,toolName:draft.toolName||sent.toolName,
    plan:draft.plan||sent.plan}
}

type PackedDraft=Omit<Draft,'outgoing'>&{outgoing?:Omit<Outgoing,'files'>&{fileCount:number}}

export function packDraft({outgoing,...draft}:Draft):PackedDraft{
  if(!outgoing)return draft
  const {files,...sent}=outgoing
  return {...draft,files:[...files,...draft.files],outgoing:{...sent,fileCount:files.length}}
}

export function unpackDraft({outgoing,...draft}:PackedDraft):Draft{
  if(!outgoing)return draft
  const {fileCount,...sent}=outgoing
  return {...draft,files:draft.files.slice(fileCount),outgoing:{...sent,files:draft.files.slice(0,fileCount)}}
}

export function formatElapsed(ms:number){
  const s=Math.max(0,Math.floor(ms/1000))
  const pair=(n:number)=>String(n).padStart(2,'0')
  return (s>=3600?pair(Math.floor(s/3600))+':':'')+pair(Math.floor(s/60)%60)+':'+pair(s%60)
}
