import {runWebFixture} from './RemoteWebFixture.mjs'

async function exercise({client,h,createRoot,Chat,HistoryCache,useState}){
  const pause=ms=>new Promise(resolve=>setTimeout(resolve,ms))
  const wait=async(test,message)=>{
    for(let n=0;n<100;n++){if(test())return;await pause(20)}
    throw Error(message)
  }
  const root=createRoot(document.body.appendChild(document.createElement('main')))
  const id='follow-qa',queue=[],requests=[],cache=new HistoryCache()
  const noop=()=>{}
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
      queue.push({token:'follow-1',local:true,text:params.text,clientMessageId:params.clientMessageId,
        canCancel:true,canEdit:true,canSteer:true,canReorder:true,attachments:['相片.png']})
      queue.push({token:'follow-2',text:'第二条',local:true,canCancel:true,canEdit:true,canReorder:true})
      return new Promise(()=>{})
    }
    if(method==='queued'){
      if(params.action==='reorder')queue.reverse()
      else if(params.action==='edit')queue.find(i=>i.token===params.token).text=params.text
      else queue.splice(queue.findIndex(i=>i.token===params.token),1)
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
  await wait(()=>requests.length===5&&!select('dialog'),'failed to steer queued message')
  const [action,details]=requests[4]
  if(action!=='queued'||details.action!=='steer'||details.token!=='follow-1'||details.expectedTurnId!=='a')throw Error('wrong queue target')
  find('引导').click()
  const field=select('textarea[aria-label="消息"]')
  Object.getOwnPropertyDescriptor(HTMLTextAreaElement.prototype,'value').set.call(field,'手动引导')
  field.dispatchEvent(new Event('input',{bubbles:true}))
  await wait(()=>!select('.send').disabled,'explicit steer disabled')
  select('.send').click()
  await wait(()=>requests.length===6,'missing steer')
  if(requests[5][0]!=='send'||requests[5][1].mode!=='steer'||requests[5][1].expectedTurnId!=='a')throw Error('wrong steer route')
  root.unmount()
}

await runWebFixture(process.argv[2],'follow-web',[
  "import {createElement as h,useState} from 'react'",
  "import {createRoot} from 'react-dom/client'",
  "import {Chat} from './Chat'",
  "import {HistoryCache} from './data'",
  "import {client} from './transport'",
  'window.check=('+exercise.toString()+')({client,h,createRoot,Chat,HistoryCache,useState})'
].join('\n'))
console.log('Follow, lost reply, queue attachment, explicit queued steer and live steer passed')
