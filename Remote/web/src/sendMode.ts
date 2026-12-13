import type {Draft} from './data'

export type SendMode='follow'|'steer'

export function routeSend(mode:SendMode, active:boolean, canQueue:boolean, canSteer:boolean, pending:boolean){
  if(!active)return canQueue&&pending?'enqueue':'send'
  if(mode==='follow')return canQueue?'enqueue':'unavailable'
  return canSteer?'steer':'unavailable'
}

type Route=Exclude<ReturnType<typeof routeSend>,'unavailable'>
export type Outgoing=Pick<Draft,'text'|'files'|'tool'|'toolName'|'plan'|'model'|'depth'|'fast'> & {
  id:string,route:Route,state:'upload'|'sending'|'uncertain'|'failed',issue?:string,relinked?:boolean
}

export function beginSend(draft:Draft,id:string,route:Route):Draft{
  const {text,files,tool,toolName,plan,model,depth,fast}=draft
  return {text:'',files:[],model,depth,fast,replies:draft.replies,
    outgoing:{id,route,state:files.length?'upload':'sending',text,files,tool,toolName,plan,model,depth,fast}}
}

export function updateSend(draft:Draft,id:string,patch?:Partial<Outgoing>):Draft{
  if(draft.outgoing?.id!==id)return draft
  return {...draft,outgoing:patch?{...draft.outgoing,...patch}:undefined}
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
