import {useEffect,useRef,useState} from 'react'
import type {Draft,History} from './data'
import {beginSend,restoreSend,updateSend,type Outgoing} from './sendMode'
import {client,DeliveryUncertain} from './transport'
import {errorText} from './ui'
import {uploadFiles} from './upload'

export type ChangeDraft=(update:Draft|((draft:Draft)=>Draft),expected?:Draft,created?:string)=>boolean
type Receipt={threadId?:string,queued?:string,occupied?:boolean,unknown?:boolean,pending?:boolean,failed?:string}
type Props={
  threadId:string,history?:History,online:boolean,draft:Draft,change:ChangeDraft,
  received:(sent:Outgoing,threadId:string,queued:boolean)=>void,failed:(reason:string)=>void
}

export function useDelivery({threadId,history,online,draft,change,received,failed}:Props){
  const sent=draft.outgoing
  const [progress,setProgress]=useState<number>()
  const [check,setCheck]=useState<{id:string}>()
  const [checkNote,setCheckNote]=useState('')
  const manual=sent?.state==='uncertain'&&sent.id===check?.id
  const canCheck=manual||!threadId||!!history?.sendReceipts
  const transfer=useRef<AbortController|undefined>(undefined)
  useEffect(()=>()=>transfer.current?.abort(),[])

  const complete=(message:Outgoing,result:Receipt)=>{
    const id=result.threadId||threadId
    if(result.failed){reject(message,result.failed);return}
    if(result.occupied){reject(message,'任务正在执行，请选择跟随或引导');return}
    if(result.pending)return
    if(result.unknown||!id||threadId&&threadId!==id||!result.threadId&&!result.queued){uncertain(message);return}
    if(change(d=>updateSend(d,message.id),undefined,threadId?undefined:id)){
      received(message,id,!!result.queued)
    }
  }
  const uncertain=(message:Outgoing,issue=message.issue||'Mac 尚未确认，请核对原对话')=>{
    change(d=>updateSend(d,message.id,{state:'uncertain',issue}))
  }
  const reject=(message:Outgoing,issue:string)=>{
    let restored=false
    const changed=change(d=>{
      if(d.outgoing?.id!==message.id)return d
      restored=!d.text&&!d.files.length&&!d.tool&&!d.plan
      if(restored)return restoreSend(d)
      return updateSend(d,message.id,{state:'failed',issue})
    })
    if(changed)failed(restored?issue:'')
  }
  const delivered=sent&&history?.items.some(i=>i.kind==='user'&&i.clientMessageId===sent.id)
  useEffect(()=>{
    if(!sent||sent.relinked||sent.state==='failed')return
    if(sent.state==='upload'){
      if(!transfer.current)reject(sent,'上传已中断')
      return
    }
    if(delivered){complete(sent,{threadId});return}
    if(!online){
      if(manual)setCheck(undefined)
      if(sent.state==='sending')uncertain(sent,'重新连接后再核对发送状态')
      return
    }
    if(!canCheck){
      if(sent.state==='uncertain')return
      const timer=setTimeout(()=>uncertain(sent),8000)
      return ()=>clearTimeout(timer)
    }
    let active=true
    let attempts=0
    const lookup=async()=>{
      let note='尚未确认发送，原消息已保留'
      try{
        const result:Receipt=await client.request('sendStatus',{clientMessageId:sent.id},7000)
        if(!active)return
        if(manual&&result.pending)note='Mac 仍在处理，原消息已保留'
        else if(result.pending&&++attempts<8){
          timer=window.setTimeout(lookup,Math.min(5000,1000*attempts))
        }else if(result.pending)uncertain(sent)
        else complete(sent,result)
      }catch(e){
        if(!active)return
        if(e instanceof DeliveryUncertain&&e.fromMac)uncertain(sent,errorText(e))
        else if(manual)note='未收到核对结果，原消息已保留'
        else uncertain(sent)
      }finally{
        if(active&&manual)setCheckNote(note)
      }
    }
    let timer=window.setTimeout(lookup,sent.state==='uncertain'?0:1800)
    return ()=>{active=false;clearTimeout(timer)}
  },[online,sent?.id,sent?.state,sent?.relinked,delivered,canCheck,check])

  const submit=async(route:Outgoing['route'],params:Record<string,unknown>)=>{
    const staged=beginSend(draft,crypto.randomUUID(),route)
    if(!change(staged,draft))return
    const message=staged.outgoing!
    const controller=new AbortController()
    transfer.current=controller
    let dispatched=false
    try{
      const files=await uploadFiles(message.files,setProgress,controller.signal)
      controller.signal.throwIfAborted()
      transfer.current=undefined
      setProgress(undefined)
      if(message.files.length&&!change(d=>updateSend(d,message.id,{state:'sending'})))return
      dispatched=true
      const result=await client.request(route==='enqueue'?'enqueue':'send',{
        ...params,...files,text:message.text.trim(),tool:message.tool,threadId:threadId||undefined,clientMessageId:message.id
      })
      complete(message,result)
    }catch(e){
      if(dispatched&&e instanceof DeliveryUncertain)uncertain(message,errorText(e))
      else reject(message,controller.signal.aborted?'':errorText(e))
    }finally{
      if(transfer.current===controller){setProgress(undefined);transfer.current=undefined}
    }
  }
  const verify=()=>{
    if(!online||sent?.state!=='uncertain'||sent.relinked||manual&&!checkNote)return
    setCheckNote('')
    setCheck({id:sent.id})
  }
  return {progress,submit,cancel:()=>transfer.current?.abort(),check:verify,
    checking:manual&&online&&!checkNote,checkNote:manual?checkNote:''}
}
