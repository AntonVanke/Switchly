import {useEffect,useEffectEvent,useRef,useState} from 'react'
import type {Draft,Item} from './data'
import {receivedQuestion,sameAnswer,type AnswerReceipt} from './questions'
import {client,DeliveryUncertain} from './transport'
import {errorText} from './ui'
import type {ChangeDraft} from './useDelivery'

type Props={
  threadId:string,online:boolean,synced:boolean,receipts:boolean,items:Item[],
  draft:Draft,change:ChangeDraft,refresh:()=>void
}

export function useAnswer({threadId,online,synced,receipts,items,draft,change,refresh}:Props){
  const [submitted,setSubmitted]=useState('')
  const [sending,setSending]=useState('')
  const [issue,setIssue]=useState<{key:string,message:string}>()
  const lock=useRef(false)
  const pending=Object.values(draft.replies||{}).find(r=>r.clientAnswerId&&r.requestId!==submitted)
  const key=pending?.requestId
  const ticket=pending?.clientAnswerId
  const answering=sending||key||''
  const status=!online?'等待重连':sending?'提交中…':!synced?'正在同步提问…':'正在核对回答…'

  const fail=(id:string,requestId:string,clientAnswerId:string|undefined,message:string)=>{
    if(clientAnswerId){
      change(d=>{
        const entry=d.replies?.[id]
        if(entry?.clientAnswerId!==clientAnswerId)return d
        return {...d,replies:{...d.replies,[id]:{...entry,clientAnswerId:undefined}}}
      })
    }
    setIssue({key:requestId,message})
  }

  const submit=async(item:Item,params:Record<string,unknown>)=>{
    const requestId=item.requestId
    if(!online||!synced||lock.current||answering||!requestId||submitted===requestId||item.answered!==undefined)return
    const clientAnswerId=receipts&&item.kind==='question'?crypto.randomUUID():undefined
    if(clientAnswerId&&!change(d=>{
      const entry=d.replies?.[item.id]
      if(!entry||entry.requestId!==requestId||entry.clientAnswerId)return d
      return {...d,replies:{...d.replies,[item.id]:{...entry,clientAnswerId}}}
    },draft))return
    lock.current=true
    setSending(requestId)
    setIssue(undefined)
    try{
      if(clientAnswerId){
        const local=client.local
        try{await local?.finishWrites(threadId)}
        catch{throw Error('回答未能保存，请检查手机存储空间后再提交')}
        if(client.local!==local)throw Error('配对已变化，请重新打开提问')
      }
      const reply=await client.request('answer',{threadId,requestId,clientAnswerId,...params},clientAnswerId?5500:undefined)
      if(!clientAnswerId||sameAnswer(reply,threadId,requestId))setSubmitted(requestId)
    }catch(error){
      if(!clientAnswerId||!(error instanceof DeliveryUncertain)){
        fail(item.id,requestId,clientAnswerId,errorText(error))
      }
    }finally{
      lock.current=false
      setSending('')
      refresh()
    }
  }

  // The ticket is saved with the draft before the only write. Remounting or
  // reconnecting can look it up, but never posts the answers a second time.
  const finish=useEffectEvent((requestId:string,id:string,result?:AnswerReceipt,reason?:string)=>{
    if(ticket!==id||key!==requestId)return
    if(sameAnswer(result,threadId,requestId)){
      setSubmitted(requestId)
      setIssue(undefined)
    }else{
      const item=Object.keys(draft.replies||{}).find(k=>draft.replies?.[k].clientAnswerId===id)
      if(item)fail(item,requestId,id,result?.failed||reason||'还未确认回答，内容已保留。请核对后再提交')
    }
    refresh()
  })
  useEffect(()=>{
    if(!online||!synced||!ticket||!key||sending)return
    let active=true,timer:number,attempt=0
    const delays=[500,1100,2200,4000]
    const lookup=async()=>{
      let result:AnswerReceipt|undefined,reason:string|undefined
      try{
        result=await client.request('answerStatus',{clientAnswerId:ticket},3500)
      }catch(error){
        if(error instanceof DeliveryUncertain&&error.fromMac)reason=errorText(error)
      }
      if(!active||client.status!=='online')return
      if(result?.failed||sameAnswer(result,threadId,key)||result?.unknown&&attempt>=1||
         !result?.pending&&(attempt>=delays.length||reason&&attempt>=2)){
        finish(key,ticket,result,reason)
      }else timer=window.setTimeout(lookup,delays[Math.min(attempt++,delays.length-1)])
    }
    void lookup()
    return ()=>{active=false;clearTimeout(timer)}
  },[threadId,online,synced,key,ticket,sending])

  const error=issue&&items.some(i=>i.requestId===issue.key&&i.answered===undefined)?issue.message:''
  const received=receivedQuestion(items,draft.replies,submitted)
  return {submit,answering,submitted,received,status,error}
}
