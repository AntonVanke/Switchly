import {runWebFixture} from './RemoteWebFixture.mjs'

async function exercise({client,h,createRoot,Chat,HistoryCache,useState,DeliveryUncertain}){
  const pause=ms=>new Promise(resolve=>setTimeout(resolve,ms))
  const wait=async(test,message)=>{
    for(let n=0;n<100;n++){if(test())return;await pause(20)}
    throw Error(message)
  }
  const root=createRoot(document.body.appendChild(document.createElement('main')))
  const id='follow-qa',queue=[],requests=[],cache=new HistoryCache()
  const noop=()=>{}
  let next=0
  const snapshot=()=>({threadId:id,state:'running',canQueue:true,canSteer:true,followQueue:true,turnId:'a',
    lastTurnId:'a',model:'astra',depth:'persistent',items:[],queued:queue.map(i=>i.token),queueItems:[...queue],sendReceipts:true})
  client.desktopOnly=true
  client.set('online')
  client.request=async(method,params)=>{
    if(method==='options')return {models:[{id:'astra',name:'Astra',depths:['persistent']}]}
    if(method==='thread'||method==='threadActions')return snapshot()
    if(method==='sendStatus')return {pending:true}
    requests.push([method,params])
    if(method==='enqueue'){
      const token='follow-'+(++next)
      queue.push({token,local:true,text:params.text,clientMessageId:params.clientMessageId,
        canCancel:true,canEdit:true,canSteer:true,canReorder:true,attachments:next===1?['相片.png']:[]})
      if(next===1)return new Promise(()=>{})
      return {threadId:id,queued:token}
    }
    if(method==='queued'){
      if(params.action==='reorder')queue.reverse()
      else if(params.action==='edit')queue.find(i=>i.token===params.token).text=params.text
      else if(params.action==='steer'&&params.token==='follow-1'){
        const item=queue.find(i=>i.token===params.token)
        Object.assign(item,{issue:'正在确认引导',uncertain:true,canEdit:false,canReorder:false,canSteer:false})
        throw new DeliveryUncertain(item.issue,true)
      }else queue.splice(queue.findIndex(i=>i.token===params.token),1)
      return {threadId:id}
    }
    if(method==='send')return {threadId:id,turnId:'a'}
    throw Error(method)
  }
  let refresh
  function Wrapper(){
    const [draft,set]=useState({text:'1',files:[]})
    const [count,next]=useState(0)
    refresh=()=>next(count+1)
    return h(Chat,{key:count,cache,mode:'follow',online:true,offline:false,connection:'已连接',host:'local',
      target:{id,title:'手机',project:''},draft,open:noop,back:noop,refresh:noop,change:(fn)=>{set(fn);return true},
      toggleSidebar:noop,device:noop,accounts:noop,usage:noop})
  }
  const select=s=>document.querySelector(s)
  const find=t=>[...document.querySelectorAll('button')].find(el=>el.textContent===t)
  root.render(h(Wrapper))
  await wait(()=>find('跟随')?.getAttribute('aria-pressed')==='true'&&!select('.send')?.disabled,'follow unavailable')
  select('.send').click()
  await wait(()=>requests.length===1,'missing follow')
  const [method,params]=requests[0]
  if(method!=='enqueue'||params.mode!=='follow'||params.text!=='1'||params.expectedTurnId!=='a')throw Error('wrong follow route')
  refresh()
  await wait(()=>select('.queueCount')&&!select('.delivery'),'receipt not reconciled by queued ID')
  async function follow(text){
    const field=select('textarea[aria-label="消息"]')
    Object.getOwnPropertyDescriptor(HTMLTextAreaElement.prototype,'value').set.call(field,text)
    field.dispatchEvent(new Event('input',{bubbles:true}))
    await wait(()=>!select('.send').disabled,'follow disabled')
    select('.send').click()
    await wait(()=>queue.some(row=>row.text===text)&&select('.queueCount')?.getAttribute('aria-label')==='发送队列 '+queue.length+' 条','missing follow '+text)
    const [method,p]=requests.at(-1)
    if(method!=='enqueue'||p.expectedTurnId!=='a'||p.mode!=='follow')throw Error('unexpected submission')
  }
  await follow('第二条')
  if(requests[0][1].clientMessageId===requests[1][1].clientMessageId)throw Error('duplicate follow id')
  select('.queueCount').click()
  await wait(()=>select('dialog')?.textContent.includes('相片.png'),'missing attachment')
  const first=()=>select('dialog .queuedMessage')
  const button=label=>[...first().querySelectorAll('button')].find(b=>(b.getAttribute('aria-label')||b.textContent)===label)
  button('下移').click()
  await wait(()=>first()?.textContent.includes('第二条'),'queue closed on reorder')
  button('编辑').click()
  await wait(()=>first().querySelector('textarea'),'missing edit field')
  const editor=first().querySelector('textarea')
  Object.getOwnPropertyDescriptor(HTMLTextAreaElement.prototype,'value').set.call(editor,'第二条已修改')
  editor.dispatchEvent(new Event('input',{bubbles:true}))
  await wait(()=>!button('保存').disabled,'disabled save')
  button('保存').click()
  await wait(()=>first()?.textContent.includes('第二条已修改')&&!first().querySelector('textarea'),'queue closed or stale after editing')
  button('撤回').click()
  await wait(()=>first()?.textContent.includes('相片.png')&&document.querySelectorAll('dialog .queuedMessage').length===1,'queue closed on partial removal')
  select('dialog .queuedMessage').querySelectorAll('button').forEach(b=>{if(b.textContent==='引导')b.click()})
  await wait(()=>requests.length===6&&select('dialog .queuedMessage [role=status]')?.textContent==='正在确认引导','missing row status')
  if(select('[role=alert]')||button('引导'))throw Error('duplicated warning or actionable uncertain item')
  const [action,details]=requests[5]
  if(action!=='queued'||details.action!=='steer'||details.token!=='follow-1'||details.expectedTurnId!=='a')throw Error('wrong queue target')
  select('dialog button[aria-label="关闭"]').click()
  await wait(()=>!select('dialog'),'queue did not close')
  await follow('第三条')
  select('.queueCount').click()
  await wait(()=>document.querySelectorAll('dialog .queuedMessage').length===2,'missing pending + new follow')
  const step=[...document.querySelectorAll('dialog .queuedMessage:last-of-type button')].find(b=>b.textContent==='引导')
  step.click()
  await wait(()=>requests.length===8&&queue.length===1&&!select('dialog'),'second queued steer')
  if(requests[7][1].token!=='follow-3'||queue[0].token!=='follow-1')throw Error('wrong item removed')
  queue.length=0
  refresh()
  await wait(()=>!select('.queueCount')&&!select('[role=alert]')&&find('跟随'),'late receipt stuck')
  find('引导').click()
  const field=select('textarea[aria-label="消息"]')
  Object.getOwnPropertyDescriptor(HTMLTextAreaElement.prototype,'value').set.call(field,'手动引导')
  field.dispatchEvent(new Event('input',{bubbles:true}))
  await wait(()=>!select('.send').disabled,'explicit steer disabled')
  select('.send').click()
  await wait(()=>requests.length===9,'missing steer')
  if(requests[8][0]!=='send'||requests[8][1].mode!=='steer'||requests[8][1].expectedTurnId!=='a')throw Error('wrong steer route')
  root.unmount()
}

await runWebFixture(process.argv[2],'follow-web',[
  "import {createElement as h,useState} from 'react'",
  "import {createRoot} from 'react-dom/client'",
  "import {Chat} from './Chat'",
  "import {HistoryCache} from './data'",
  "import {client,DeliveryUncertain} from './transport'",
  'window.check=('+exercise.toString()+')({client,h,createRoot,Chat,HistoryCache,useState,DeliveryUncertain})'
].join('\n'))
console.log('Follow, lost reply, queue attachment, explicit queued steer and live steer passed')
