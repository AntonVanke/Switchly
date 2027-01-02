import {runWebFixture} from './RemoteWebFixture.mjs'

async function exercise({h,createRoot,client,WatchHandoff,AccountPage,WatchInstall}){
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
  window.switchlyInstaller={astrobox:false,fitness:true,busy:false,result:''}
  const find=text=>[...document.querySelectorAll('button')].find(b=>b.textContent.includes(text))
  const change=()=>window.dispatchEvent(new Event('switchly:update'))
  root.render(h(WatchInstall,{paired:true}))
  await wait(()=>find('安装到手表'),'installer missing while disabled')
  find('安装到手表').click()
  await wait(()=>find('获取 AstroBox')&&find('保存 RPK'),'installer fallback')
  window.switchlyInstaller={...window.switchlyInstaller,astrobox:true}
  change()
  await wait(()=>find('通过 AstroBox 安装'),'installer after returning to Switchly')
  window.switchlyInstaller={...window.switchlyInstaller,result:'请查看安装结果'}
  window.switchlyS3={enabled:true,ready:true,installed:false}
  change()
  await wait(()=>find('检查安装状态'),'missing recheck')
  if(find('在手表上打开'))throw Error('Handing off a file did not confirm installation')
  window.switchlyS3={enabled:true,ready:true,installed:true}
  change()
  await wait(()=>find('在手表上打开')&&find('重新安装到手表'),'installed state')
  root.unmount()
}

await runWebFixture(process.argv[2],'xiaomi-phone',[
  "import {createElement as h} from 'react'",
  "import {createRoot} from 'react-dom/client'",
  "Object.defineProperty(navigator,'userAgent',{value:'SwitchlyAndroid/0.35.1'})",
  "window.check=Promise.all([import('./transport'),import('./WatchHandoff'),import('./Accounts'),import('./Android')])",
  ".then(([{client},{WatchHandoff},{AccountPage},{WatchInstall}])=>("+exercise.toString()+")({h,createRoot,client,WatchHandoff,AccountPage,WatchInstall}))"
].join('\n'))
console.log('S3 phone WebView message port, task handoff, account confirmation opt-out and watch installation states passed')
