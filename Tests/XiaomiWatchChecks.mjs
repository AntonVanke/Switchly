import assert from 'node:assert/strict'
import {execFileSync} from 'node:child_process'
import {mkdtempSync,rmSync} from 'node:fs'
import {tmpdir} from 'node:os'
import {join} from 'node:path'
import vm from 'node:vm'
import {createS3Bridge} from '../Remote/web/src/s3.ts'
import {DeliveryUncertain} from '../Remote/web/src/transport.ts'

const dir=mkdtempSync(join(tmpdir(),'switchly-s3-'))
const requests=[],writes=[],handoffs=[],lookups=[]
const thread='task8',request=thread+'/call123'
const tasks=Array.from({length:14},(_,i)=>({
  id:'task'+i,title:'任务'+i+'「今日用量」📈',state:i===8?'waiting':'idle',
  project:'项目',updatedAt:i,snippet:'PRIVATE'
}))
const users=[
  {id:8,current:true,name:'Studio@example.com',authorized:true,quotas:{'5h':{remaining:72}}},
  {id:9,current:false,name:'Home',authorized:true,quotas:{}}
]
const questions=[
  {id:'day',question:'统计哪一天？',options:[{label:'今天'},{label:'昨天'}]},
  {id:'group',question:'如何分组？',options:[{label:'个人'},{label:'团队📊'}]}
]
const card={kind:'question',requestId:request,questions}
let history={state:'waiting',answerReceipts:true,items:[{kind:'user',text:'PRIVATE'},card]}
let record='',scope='paired',status={threadId:thread,requestId:request},buzz=0
async function mac(method,args){
  switch(method){
    case 'threads': assert.equal(args.watch,true); return {threads:structuredClone(tasks)}
    case 'thread': assert.deepEqual(args,{threadId:thread,watch:true}); return structuredClone(history)
    case 'accounts': return {host:'Mac',accounts:structuredClone(users)}
    case 'speed': return {models:[],generated:[{latest:87.5,lastAt:123,day:{tokens:127,milliseconds:2000},hours:[]}]}
    case 'answer':
      writes.push(args)
      throw new DeliveryUncertain('未收到回复')
    case 'answerStatus': lookups.push(args.clientAnswerId); return status
    default: assert.fail(method)
  }
}
const bridge=createS3Bridge(mac,()=>scope,target=>handoffs.push(target))
const connection={send({data}){
  if(data.op==='answer')assert.equal(JSON.parse(record).ticket,data.ticket)
  requests.push(JSON.parse(JSON.stringify(data)))
}}
const modules={
  '@app-module/system.interconnect':{instance:()=>connection},
  '@app-module/system.storage':{
    get({success}){success(record)},
    set({value,success}){record=value;success()}
  },
  '@app-module/system.vibrator':{vibrate(){buzz++}}
}
const aiot={
  __ci__:(ctx,render)=>ctx.__opts__.shown()?render():[],
  __cf__:(ctx,each)=>ctx.__opts__.exp().flatMap((item,i)=>each(i,item)),
  __ce__:(name,ctx,children)=>({name,value:ctx.__opts__.value?.(),events:ctx.__opts__.events,children:children.flat()})
}
function boot(){
  const runtime=vm.createContext({$app_require$:name=>modules[name],aiot,setInterval,clearInterval,setTimeout,clearTimeout})
  const env={}
  function load(path){
    const code=execFileSync('unzip',['-p','dist/Switchly-S3.rpk',path],{encoding:'utf8'})
    const define=vm.runInContext('('+code.replace(/^export default /,'')+')',runtime)
    const target={}
    define(runtime,env,env,target,{})
    return target
  }
  load('app.js')
  const page={}
  load('pages/index/index.js').entry(page)
  const ctx=page.default
  Object.assign(ctx,ctx.data)
  ctx.onInit()
  ctx.onShow()
  return ctx
}
let watch
function stop(){
  watch.onHide()
  watch.onDestroy()
}
function tap(name,index=0){
  const k=watch.dial.actions.findIndex(a=>a.name===name&&a.index===index)
  assert.notEqual(k,-1,watch.snapshot.page+' / '+name+' / '+index)
  watch.start()
  watch.template(watch).children.filter(c=>c.events?.click)[k].events.click({})
}
const visible=value=>watch.template(watch).children.some(c=>c.name==='text'&&c.value===value)
const send=m=>bridge(JSON.stringify(m))
async function transfer(op){
  const m=requests.shift()
  assert.equal(m.op,op)
  const input=await send(m)
  assert.doesNotMatch(input,/PRIVATE|example.com/)
  const frames=execFileSync('java',['-cp',dir,'com.antonvanke.switchly.FrameRunner'],{encoding:'utf8',input})
    .trimEnd().split('\n').reverse()
  for(const frame of frames)assert(Buffer.byteLength(frame)<=800)
  if(m.view==='task')assert(frames.length>1)
  connection.onmessage({data:frames[0]})
  for(const data of frames)connection.onmessage({data})
  return m
}
try{
  execFileSync('javac',['--release','11','-d',dir,'Remote/android/src/S3Frames.java','Remote/android/tests/FrameRunner.java'])
  watch=boot()
  await transfer('get')
  assert.equal(watch.snapshot.tasks.length,12)
  tap('question');tap('pick');tap('pick',1);tap('edit');tap('pick',1);tap('send')
  const submission=await transfer('answer')
  assert.deepEqual(writes,[{threadId:thread,requestId:request,clientAnswerId:submission.ticket,answers:{day:['昨天'],group:['团队📊']}}])
  assert.equal(watch.snapshot.page,'unknown')
  assert.equal(JSON.parse(await send(submission)).data.receipt,'unknown')
  stop()
  watch=boot()
  await transfer('status')
  assert.equal(watch.snapshot.page,'receipt')
  assert.deepEqual(lookups,[submission.ticket])
  assert.equal(record,'')
  assert.equal(buzz,1)

  tap('home');await transfer('get')
  watch.swipe({direction:'left'});await transfer('get')
  assert(visible('72')&&visible('-')&&visible('Studio'))
  tap('accounts');tap('user',1);tap('phone');await transfer('phone')
  assert.deepEqual(handoffs,[{accountId:9}])
  tap('back');tap('back');watch.swipe({direction:'left'});await transfer('get')
  assert(visible('87.5'))
  tap('average')
  assert(visible('63.5'))

  stop()
  record=JSON.stringify({thread,request,ticket:crypto.randomUUID()})
  status={unknown:true}
  watch=boot()
  await transfer('status')
  tap('confirmClear')
  assert(record)
  tap('clear')
  assert.equal(record,'')
  await transfer('get')
  tap('question');tap('pick');tap('pick');tap('send')
  questions[0].options.reverse()
  await transfer('answer')
  assert.equal(watch.snapshot.page,'offline')
  assert.equal(record,'')

  const get=async()=>JSON.parse(await send({v:1,id:'x',op:'get',view:'task'})).data
  questions[0].multi=true
  assert.equal((await get()).form,undefined)
  questions[0].multi=false
  history.items.push({kind:'approval'})
  assert.equal((await get()).form,undefined)
  history.items.pop()
  const ticket=(await get()).form.ticket
  users[1].name='Changed'
  assert(JSON.parse(await send({v:1,id:'b',op:'phone',account:9})).error)
  assert.equal(handoffs.length,1)
  scope='different'
  assert.equal(JSON.parse(await send({...submission,ticket})).data.receipt,'unknown')
  assert.equal(writes.length,1)
  assert.equal(requests.length,0)
  console.log('S3 signed package, Android frames and phone bridge passed · pagination, edits, loss, restart, receipts, quota, speed, handoff and stale requests')
}finally{
  if(watch?.snapshot)stop()
  rmSync(dir,{recursive:true,force:true})
}
