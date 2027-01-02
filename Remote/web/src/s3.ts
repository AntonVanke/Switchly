import type {Accounts,History,Question,Thread} from './data'
import {sameAnswer,type AnswerReceipt} from './questions.ts'
import {DeliveryUncertain} from './transport.ts'

type Task=Omit<Thread,'state'>&{state:Thread['state']|'approval'}
type Totals={tokens:number,milliseconds:number}
type Model={lastAt:number,latest?:number,day:Totals,hours:Totals[],baseline?:number}
type WatchRequest={v:number,id:string,op:string,view?:string,thread?:string,account?:number,
  ticket?:string,request?:string,picks?:number[]}
type Rpc=(method:string,params:Record<string,unknown>,timeout:number)=>Promise<any>
type Card={thread:string,request:string,ticket:string,questions:Question[],scope:string}
export type S3Target={thread:Thread}|{accountId:number}

const clip=(s:string,n:number)=>{
  const letters=Array.from(s.replace(/\s+/g,' ').trim())
  return letters.length<=n?letters.join(''):letters.slice(0,n-1).join('')+'…'
}
const bytes=(s:string)=>new TextEncoder().encode(s).length
function canPick(q:Question){
  return q.id&&q.question&&Array.from(q.question).length<=120&&!q.multi&&q.options?.length&&q.options.length<=9&&
    q.options.every(o=>o.label.trim()&&Array.from(o.label).length<=48)&&new Set(q.options.map(o=>o.label)).size===q.options.length
}
function prompt(history:History){
  return history.items.findLast(i=>i.kind==='question'&&i.requestId&&i.answered===undefined)
}
function matches(history:History,card:Card){
  const item=prompt(history)
  const order=(qs:Question[])=>JSON.stringify(qs.map(q=>[q.id,q.header,q.question,q.multi,q.options?.map(o=>[o.label,o.description])]))
  return !approval(history)&&item?.requestId===card.request&&!!item.questions&&order(item.questions)===order(card.questions)
}
function approval(h:History&{watchApproval?:boolean}){
  return h.watchApproval||h.items.some(i=>i.kind==='approval'&&i.answered===undefined&&(!i.turnId||i.turnId===h.lastTurnId))
}
const rate=(t:Totals)=>t.milliseconds&&t.tokens?Math.round(t.tokens*10000/t.milliseconds)/10:null
const decimal=(n?:number)=>n==null?null:Math.round(n*10)/10
function speed({models,generated}:{models:Model[],generated?:Model[]}){
  const a=generated?.[0],b=models[0]
  const m=a&&a.lastAt>=(b?.lastAt??0)?a:b
  return m?{current:decimal(m.latest),average:rate(m.day),baseline:decimal(m.baseline),samples:m.hours.slice(-24).map(rate)}:{samples:[]}
}
function summary(account:Accounts['accounts'][number]){
  const quota=(period:'5h'|'7d')=>{
    const q=account.quotas[period]
    return [q?.remaining??null,q?.resetAt??null]
  }
  return {id:account.id,name:clip(account.name.split('@')[0],18),current:account.current,
    enabled:account.authorized&&!account.authorizationExpired,values:[quota('5h'),quota('7d')]}
}
const accountIdentity=(a:Accounts['accounts'][number])=>JSON.stringify([a.id,a.name,a.plan])
const expired='提问已变化，请重新查看'
const empty='请重新选择任务'
const priority=(s:string)=>['waiting','approval'].includes(s)?0:['running','thinking','reconnecting'].includes(s)?1:2

// Only expose compact views and answer indexes to the watch, never a generic Mac RPC channel.
export function createS3Bridge(rpc:Rpc,scope:()=>string,handoff:(target:S3Target)=>void){
  let card:Card|undefined
  let tasks:Task[]=[]
  const accounts=new Map<number,string>()
  let session=''
  async function run(m:WatchRequest,identity:string){
    function current(){
      if(!identity||scope()!==identity)throw Error('请重新连接手机')
    }
    async function read(method:string,params:Record<string,unknown>={}){
      const value=await rpc(method,params,9000)
      current()
      return value
    }
    const details=(threadId:string):Promise<History>=>read('thread',{threadId,watch:true})
    if(m.op==='get'&&m.view==='speed')return {speed:speed(await read('speed'))}
    if(m.op==='get'&&m.view==='quota'){
      const data:Accounts=await read('accounts')
      const list=data.accounts.slice().sort((a,b)=>Number(b.current)-Number(a.current)).slice(0,24)
      accounts.clear()
      for(const a of list)accounts.set(a.id,accountIdentity(a))
      return {accounts:list.map(summary)}
    }
    if(m.op==='get'&&m.view==='task'){
      const [page,users]:[{threads:Task[]},Accounts]=await Promise.all([read('threads',{watch:true}),read('accounts')])
      const rows=page.threads.slice().sort((a,b)=>priority(a.state)-priority(b.state))
      const selected=m.thread?rows.find(t=>t.id===m.thread):rows[0]
      if(!selected&&m.thread)throw Error('任务已移出最近列表')
      if(!selected){tasks=[];card=undefined;return {tasks:[],host:clip(users.host,18)}}
      const h=await details(selected.id)
      const item=prompt(h)
      const state=approval(h)?'approval':item?'waiting':h.state
      tasks=rows.slice(0,12)
      if(!tasks.includes(selected))tasks[tasks.length-1]=selected
      selected.state=state
      const activity=h.items.filter(i=>(i.kind==='activity'||i.kind==='error')&&
        (!h.lastTurnId||!i.turnId||i.turnId===h.lastTurnId)).slice(-3).reverse().map(i=>clip(i.title||i.text,30))
      const questions=item?.questions
      let form
      if(state==='waiting'&&item?.requestId&&h.answerReceipts!==false&&questions?.length&&questions.length<=8&&
        questions.every(canPick)&&new Set(questions.map(q=>q.id)).size===questions.length&&bytes(JSON.stringify(item.requestId))<360){
        if(!card||card.thread!==selected.id||!matches(h,card)){
          card={ticket:crypto.randomUUID(),thread:selected.id,request:item.requestId,questions,scope:identity}
        }
        form={ticket:card.ticket,request:card.request,questions:questions.map(q=>({title:q.question,options:q.options!.map(o=>o.label)}))}
        if(bytes(JSON.stringify(form))>4200)form=undefined
      }
      if(!form)card=undefined
      const start=h.startedAt??selected.startedAt
      const duration=h.durationMs??(start&&priority(state)<2?Date.now()-start*1000:selected.durationMs)
      return {tasks:tasks.map(t=>({id:t.id,title:clip(t.title,28),state:t.state})),thread:selected.id,
        host:clip(users.host,18),seconds:duration==null?null:Math.max(0,Math.floor(duration/1000)),activity,form}
    }
    if(m.op==='phone'){
      if(m.account!==undefined){
        const data:Accounts=await read('accounts')
        const a=data.accounts.find(a=>a.id===m.account)
        if(!a||a.current||!a.authorized||a.authorizationExpired||accountIdentity(a)!==accounts.get(a.id))
          throw Error('请在手机核对账号')
        handoff({accountId:a.id})
      }else{
        const t=tasks.find(t=>t.id===m.thread)
        if(!t)throw Error(empty)
        const {id,title,project,projectId,cwd,updatedAt}=t
        handoff({thread:{id,title,project,projectId,cwd,updatedAt,state:t.state==='approval'?'waiting':t.state}})
      }
      return {handoff:true}
    }
    if(!m.ticket||!m.thread||!m.request||!/^[\da-f-]{36}$/i.test(m.ticket))throw Error('无效的手表请求')
    const clientAnswerId=m.ticket
    let reply:AnswerReceipt
    if(m.op==='answer'){
      const saved=card
      if(!saved||saved.scope!==identity||saved.ticket!==clientAnswerId||m.thread!==saved.thread||m.request!==saved.request)
        return {receipt:'unknown'}
      const picks=m.picks
      if(!Array.isArray(picks)||picks.length!==saved.questions.length||!saved.questions.every((q,i)=>
        Number.isInteger(picks[i])&&q.options?.[picks[i]]))throw Error('请重新核对选项')
      const answers=Object.fromEntries(saved.questions.map((q,i)=>[q.id,[q.options![picks[i]].label]]))
      const latest=await details(saved.thread)
      if(card!==saved)return {receipt:'unknown'}
      card=undefined
      if(!matches(latest,saved))throw Error(expired)
      try{
        reply=await rpc('answer',{clientAnswerId,requestId:saved.request,threadId:saved.thread,answers},6500)
      }catch(error){
        if(error instanceof DeliveryUncertain)return {receipt:'unknown'}
        throw error
      }
    }else if(m.op==='status'){
      reply=await read('answerStatus',{clientAnswerId})
    }else throw Error('无效的手表请求')
    if(reply.failed)return {receipt:'failed',error:clip(reply.failed,36)}
    return {receipt:sameAnswer(reply,m.thread,m.request)?'ok':reply.pending?'pending':'unknown'}
  }
  return async (payload:string)=>{
    const m:WatchRequest=JSON.parse(payload)
    if(m.v!==1||typeof m.id!=='string'||!m.id||m.id.length>32)throw Error('无效的手表消息')
    const identity=scope()
    if(session!==identity){card=undefined;tasks=[];accounts.clear();session=identity}
    try{
      if(!identity)throw Error('请在手机连接 Mac')
      const data=await run(m,identity)
      return JSON.stringify({v:1,id:m.id,data})
    }catch(error){
      const issue=error instanceof Error?error.message:'手机处理失败'
      return JSON.stringify({v:1,id:m.id,error:clip(issue,40)})
    }
  }
}
