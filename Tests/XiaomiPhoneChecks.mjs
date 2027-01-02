import {runWebFixture} from './RemoteWebFixture.mjs'

async function exercise({h,createRoot,client,WatchHandoff,AccountPage}){
  const root=createRoot(document.body.appendChild(document.createElement('main')))
  const wait=async(check,name)=>{
    for(let i=0;i<100;i++){
      if(check())return
      await new Promise(done=>setTimeout(done,20))
    }
    throw Error('Watch S3 '+name)
  }
  let opened,switched=0,seq=0,reads=0
  const thread={id:crypto.randomUUID(),project:'测试',projectId:'p',state:'idle',title:'新对话'}
  const users={value:{accountActions:true,accounts:[
    {id:1,current:true,name:'Studio',authorized:true,quotas:{}},
    {id:2,current:false,name:'Work',authorized:true,quotas:{}}
  ]},run(){switched++}}
  client.status='online'
  client.local={id:'paired'}
  client.request=async method=>{
    switch(method){
      case 'handoff.current': return {}
      case 'accounts': reads++;return {...users.value,host:'Mac'}
      case 'threads': return {threads:[thread]}
      case 'thread': return {state:thread.state,items:[]}
      default: throw Error('Unexpected method '+method)
    }
  }
  const render=account=>root.render(h('div',null,
    h(WatchHandoff,{online:true,alerts:false,openThread:t=>{opened=t},openAccount:render}),
    account&&h(AccountPage,{users,online:true,wide:false,initial:account,showStats(){}})
  ))
  render()
  const channel=new MessageChannel()
  window.switchlyS3={enabled:true,ready:true}
  window.dispatchEvent(new MessageEvent('message',{data:'switchly:events',ports:[channel.port2]}))
  const replies=[]
  channel.port1.onmessage=e=>replies.push(JSON.parse(e.data.slice(3)))
  async function submit(payload){
    const id='s'+(++seq)
    channel.port1.postMessage('s3:'+JSON.stringify({v:1,id,...payload}))
    await wait(()=>replies.length,'missing message')
    const reply=replies.shift()
    if(reply.id!==id||reply.error)throw Error('Wrong reply '+JSON.stringify(reply))
    return reply.data
  }
  const button=()=>document.querySelector('.watchHandoff .link')
  await submit({op:'get',view:'task'})
  await submit({op:'phone',thread:thread.id})
  await wait(button,'open thread')
  if(opened)throw Error('Thread opened automatically')
  button().click()
  await wait(()=>opened?.id===thread.id&&!button(),'wrong thread')
  await submit({op:'get',view:'quota'})
  await submit({op:'phone',account:2})
  await wait(button,'open account')
  client.emit({event:'handoff'})
  await new Promise(done=>setTimeout(done,50))
  button().click()
  await wait(()=>document.querySelector('dialog[open]')?.textContent.includes('Work'),'no confirmation')
  if(switched)throw Error('Switched without confirmation')
  const before=reads
  window.switchlyS3.enabled=false
  channel.port1.postMessage('s3:'+JSON.stringify({op:'get',view:'quota',id:'off',v:1}))
  await new Promise(done=>setTimeout(done,100))
  if(replies.length||reads!==before)throw Error('Disabled bridge still responding')
  channel.port1.close()
  root.unmount()
}

await runWebFixture(process.argv[2],'xiaomi-phone',[
  "import {createElement as h} from 'react'",
  "import {createRoot} from 'react-dom/client'",
  "Object.defineProperty(navigator,'userAgent',{value:'SwitchlyAndroid/0.35.0'})",
  "window.check=Promise.all([import('./transport'),import('./WatchHandoff'),import('./Accounts')])",
  ".then(([{client},{WatchHandoff},{AccountPage}])=>("+exercise.toString()+")({h,createRoot,client,WatchHandoff,AccountPage}))"
].join('\n'))
console.log('S3 phone WebView message port, task handoff, account confirmation and opt-out passed')
