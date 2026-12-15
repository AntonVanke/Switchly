import {useState} from 'react'
import {ArrowDown,ArrowUp,Clock3,CornerDownRight,Play} from 'lucide-react'
import type {Draft,History} from './data'
import {restoreSend,updateSend} from './sendMode'
import type {ChangeDraft,useDelivery} from './useDelivery'
import {IconButton,Problem,Sheet} from './ui'

type StatusProps={draft:Draft,change:ChangeDraft,delivery:ReturnType<typeof useDelivery>,check?:()=>void}
export function DeliveryStatus({draft,change,delivery,check}:StatusProps){
  const [detail,setDetail]=useState(false)
  const [restoring,setRestoring]=useState(false)
  const sent=draft.outgoing!
  const failed=sent.state==='failed'
  const verify=sent.state==='uncertain'
  const uploading=sent.state==='upload'
  const location=sent.issue?.includes('仍在 Mac 输入框')?'仍在 Mac 输入框':'待核对'
  const alert=failed||verify&&!delivery.confirming
  const status=failed?'上一条未发送':delivery.confirming||(verify?location:uploading?'正在上传':sent.route==='enqueue'?'正在排队':sent.route==='steer'?'正在引导':'正在发送')
  const merge=!!(draft.text||draft.files.length||draft.tool||draft.plan)
  const restoreLabel=merge?'合并到草稿':'放回草稿'
  return <>
    <div role="status" className={'notice delivery'+(alert?'':' live')}>
      {uploading?<><span>上传附件 {delivery.progress??0}%</span><progress max="100" value={delivery.progress||0}/>
        <button className="link" onClick={delivery.cancel}>取消</button></>:<>
        <span>{status}</span><span className="txt">{sent.text||sent.files[0]?.name}</span>
        <button className="link" onClick={()=>setDetail(true)}>{alert?'处理':'查看'}</button>
      </>}
    </div>
    {detail&&<Sheet title={status} close={()=>{setDetail(false);setRestoring(false)}}>
      <div className="messagePreview">{sent.text}</div>
      {sent.files.map((f,i)=><div className="details txt" key={i}>{f.name}</div>)}
      {sent.issue&&!delivery.confirming&&<Problem message={sent.issue}/>}
      {verify&&!sent.relinked&&check&&<button className="primary wide" disabled={delivery.checking}
        onClick={()=>{setRestoring(false);check()}}>{delivery.checking?'正在核对…':'核对发送状态'}</button>}
      {delivery.checkNote&&<div className="details" role="status">{delivery.checkNote}</div>}
      {verify&&restoring?<><div className="details">请先确认 Mac 上没有发出这条消息。{restoreLabel}后不会自动发送。</div>
        <div className="cta">
          <button className="secondary" onClick={()=>setRestoring(false)}>取消</button>
          <button className="secondary" onClick={()=>change(restoreSend,draft)}>确认未发送，{restoreLabel}</button>
        </div></>:(verify||failed)&&<div className="cta">
          <button className="secondary" disabled={delivery.checking} onClick={()=>change(d=>updateSend(d,sent.id))}>{verify?'确认已发送':'丢弃'}</button>
          <button className={verify?'secondary':'primary'} disabled={delivery.checking}
            onClick={()=>verify?setRestoring(true):change(restoreSend,draft)}>{restoreLabel}</button>
        </div>}
    </Sheet>}
  </>
}

type QueueProps={
  queued:string[],items:History['queueItems'],synced:boolean,active:boolean,expectedTurnId?:string,
  working:boolean,blocked:boolean,close:()=>void,error:string,run:(params:Record<string,unknown>)=>Promise<boolean>
}
export function MessageQueue({queued,items,synced,active,expectedTurnId,working,blocked,close,error,run}:QueueProps){
  const [editing,setEditing]=useState<{token:string,text:string,original:string}>()
  return <Sheet title="发送队列" close={close}>
    {!synced||!queued.length?<div className="details">{synced?'队列已清空':'等待同步'}</div>:
      queued.map((token,index)=>{
        const at=(position:number)=>items?.find(row=>row.token===queued[position])
        const item=at(index)
        const up=item?.canReorder&&at(index-1)?.canReorder
        const down=item?.canReorder&&at(index+1)?.canReorder
        const edit=editing?.token===token?editing:undefined
        return <section className="queuedMessage" key={token}>
          {edit?<><textarea className="field" rows={4} value={edit.text} aria-label="编辑待发消息"
            readOnly={working} onChange={e=>setEditing({...edit,text:e.target.value})}/>
            <div className="row">
              <button className="link" disabled={working} onClick={()=>setEditing(undefined)}>取消编辑</button>
              <button className="link" disabled={working||(!edit.text.trim()&&!item?.attachments?.length)||edit.text.trim()===edit.original}
                onClick={async()=>{
                  if(await run({action:'edit',token,text:edit.text.trim(),expectedText:edit.original}))setEditing(undefined)
                }}>保存</button>
            </div>
          </>:<>
            <div className="row"><Clock3/><span className="messagePreview">{item?.text||'待发消息 '+(index+1)}</span></div>
            {!!item?.attachments?.length&&<div className="details messagePreview">{item.attachments.join('、')}</div>}
            {item?.issue&&<div className="details" role="status">{item.issue}</div>}
            <div className="row">
              {(up||down)&&<div className="queueMove">
                <IconButton label="上移" icon={ArrowUp} disabled={working||!up}
                  onClick={()=>run({action:'reorder',token,order:queued,direction:'up'})}/>
                <IconButton label="下移" icon={ArrowDown} disabled={working||!down}
                  onClick={()=>run({action:'reorder',token,order:queued,direction:'down'})}/>
              </div>}
              {!active&&!index&&item?.canStart!==false&&<button className="link" disabled={working||blocked}
                onClick={()=>run({action:'start',token,expectedTurnId})}><Play/>立即发送</button>}
              {active&&expectedTurnId&&item?.canSteer&&<button className="link" disabled={working||blocked}
                onClick={()=>run({action:'steer',token,expectedTurnId})}><CornerDownRight/>引导</button>}
              {item?.canEdit&&<button className="link" disabled={working}
                onClick={()=>setEditing({token,text:item.text,original:item.text})}>编辑</button>}
              {item?.canCancel!==false&&<button className="link" disabled={working} onClick={()=>run({action:'cancel',token})}>{item?.uncertain?'移除记录':'撤回'}</button>}
            </div>
          </>}
        </section>
      })}
    {error&&<Problem message={error}/>}
  </Sheet>
}
