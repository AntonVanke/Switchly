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
  window.switchlyInstaller={fitness:true,busy:false,installing:false,progress:-1,result:'',synced:false,count:0}
  const find=text=>[...document.querySelectorAll('button')].find(b=>b.textContent.includes(text))
  const change=values=>{
    window.switchlyInstaller={...window.switchlyInstaller,...values}
    window.dispatchEvent(new Event('switchly:update'))
  }
  const actions=[]
  const showInstaller=paired=>root.render(h(WatchInstall,{paired,navigate:url=>actions.push(url)}))
  const click=(text,path)=>{
    const button=find(text)
    if(!button||button.disabled)throw Error('Unavailable S3 action '+text)
    button.click()
    if(actions.length!==1||actions.pop()!=='switchly://s3/'+path)throw Error('Wrong S3 action '+path)
  }
  const login='登录小米账号并同步',devices='选择手表并安装',sync='重新同步设备',logout='退出小米账号'
  const primary=()=>document.querySelector('dialog[open] .primary')?.textContent
  showInstaller(true)
  await wait(()=>find('安装到手表'),'installer missing while disabled')
  find('安装到手表').click()
  await wait(()=>primary()===login,'Xiaomi login not primary')
  const copy=document.querySelector('.s3Install').textContent
  if(!copy.includes('v0.37.0')||!copy.includes('自动匹配')||!copy.includes('本机')||!copy.includes('本次')||
    /AuthKey|密钥|AstroBox/.test(copy)||find(devices)||find(sync)||find(logout))throw Error('Incorrect sign-in state')
  click('使用设备密钥安装','install')
  click('保存 RPK','save')
  click('打开小米运动健康','fitness')
  click('开启手表连接并检测','retry')
  click(login,'login')
  if(find(devices)||find(logout))throw Error('Premature Xiaomi login')
  change({busy:true})
  await wait(()=>find(login)?.disabled,'login did not lock')
  if([...document.querySelectorAll('dialog[open] .cardrow')].some(b=>!b.disabled))throw Error('Actions during sign-in')
  change({busy:false,synced:true,count:0})
  await wait(()=>find(devices)?.disabled&&find(sync)&&find(logout),'empty device list')
  if(find(login)||!document.body.textContent.includes('未找到匹配的手表'))throw Error('Empty sync state')
  click(sync,'sync')
  change({count:2})
  await wait(()=>primary()===devices&&document.body.textContent.includes('已同步 2 台设备'),'device count')
  click(devices,'devices')
  change({installing:true,busy:true,progress:58,result:'正在传输安装包'})
  await wait(()=>document.querySelector('.s3Install progress')?.value===58&&find('停止连接'),'transfer or cancellation missing')
  if([devices,login,sync,logout,'保存 RPK','使用设备密钥安装'].some(find))throw Error('Duplicate actions during transmission')
  click('停止连接','cancel')
  change({installing:false,busy:false,result:'安装已取消'})
  await wait(()=>find(devices)&&document.body.textContent.includes('安装已取消'),'cancelled transfer')
  click(devices,'devices')
  change({installing:true,busy:true,progress:-1,result:'传输完成，等待手表确认安装…'})
  await wait(()=>document.body.textContent.includes('等待手表确认安装')&&document.querySelector('progress:indeterminate'),'missing result phase')
  window.switchlyS3={enabled:true,ready:true,installed:false}
  change({installing:false,busy:false,result:'手表已确认安装'})
  await wait(()=>find('检查安装状态'),'missing recheck')
  if(find('在手表上打开'))throw Error('Only the Xiaomi bridge can confirm launch availability')
  click('检查安装状态','retry')
  window.switchlyS3={enabled:true,ready:true,installed:true}
  change()
  await wait(()=>primary()==='在手表上打开'&&find(devices),'installed state')
  click('在手表上打开','launch')
  click(logout,'logout')
  change({synced:false,count:0,fitness:false,result:''})
  await wait(()=>find(login)&&!find(devices)&&!find(sync)&&!find(logout),'logout state')
  if(find('打开小米运动健康')||document.querySelector('.s3Devices'))throw Error('Stale device details')
  showInstaller(false)
  await wait(()=>primary()===login&&!find('在手表上打开'),'install before Mac pairing')
  click(login,'login')
  root.unmount()
}

await runWebFixture(process.argv[2],'xiaomi-phone',[
  "import {createElement as h} from 'react'",
  "import {createRoot} from 'react-dom/client'",
  "Object.defineProperty(navigator,'userAgent',{value:'SwitchlyAndroid/0.37.0'})",
  "window.check=Promise.all([import('./transport'),import('./WatchHandoff'),import('./Accounts'),import('./Android')])",
  ".then(([{client},{WatchHandoff},{AccountPage},{WatchInstall}])=>("+exercise.toString()+")({h,createRoot,client,WatchHandoff,AccountPage,WatchInstall}))"
].join('\n'))
console.log('S3 WebView handoff, account confirmation, native Xiaomi actions and watch installation states passed')
