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
  window.switchlyInstaller={fitness:true,busy:false,installing:false,progress:-1,result:'',
    synced:false,count:0,saved:false,storedCount:0,storageError:false}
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
  const login='登录小米账号并同步',devices='选择手表并安装',sync='重新同步设备',logout='退出小米账号',forget='移除本地手表'
  const primary=()=>document.querySelector('dialog[open] .primary')?.textContent
  showInstaller(true)
  await wait(()=>find('安装到手表'),'installer missing while disabled')
  find('安装到手表').click()
  await wait(()=>primary()===login,'Xiaomi login not primary')
  const copy=document.querySelector('.s3Install').textContent
  if(!copy.includes('v0.38.0')||!copy.includes('首次授权')||!copy.includes('加密保存在本机')||!copy.includes('离线安装')||
    /AuthKey|本次安装|AstroBox/.test(copy)||[devices,sync,logout,forget].some(find))throw Error('Incorrect sign-in state')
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
  if(find(forget)||document.body.textContent.includes('已保存'))throw Error('Unsaved devices marked as stored')
  change({saved:true,storedCount:1})
  await wait(()=>document.body.textContent.includes('已同步 2 台设备')&&document.body.textContent.includes('本机已保存 1 台'),'local subset')
  change({storedCount:2})
  await wait(()=>find(forget)&&document.body.textContent.includes('本机已保存 2 台手表'),'stored device count')
  const sheet=document.querySelector('dialog[open]')
  sheet.style.width='320px'
  sheet.style.maxHeight='360px'
  sheet.scrollTop=sheet.scrollHeight
  if(!sheet.scrollTop||sheet.scrollWidth>sheet.clientWidth||
    find('保存 RPK').getBoundingClientRect().bottom>sheet.getBoundingClientRect().bottom+1)throw Error('Small screen install sheet overflow')
  sheet.scrollTop=0
  click(devices,'devices')
  change({installing:true,busy:true,progress:58,result:'正在传输安装包'})
  await wait(()=>document.querySelector('.s3Install progress')?.value===58&&find('停止连接'),'transfer or cancellation missing')
  if([devices,login,sync,logout,forget,'保存 RPK','使用设备密钥安装'].some(find))throw Error('Duplicate actions during transmission')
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
  await wait(()=>primary()===devices&&find('在手表上打开'),'installed state')
  click('在手表上打开','launch')
  click(logout,'logout')
  change({synced:false,fitness:false,result:''})
  await wait(()=>primary()===devices&&find(sync)&&find(forget)&&!find(logout),'logout keeps local devices')
  if(find(login)||find('打开小米运动健康')||!document.body.textContent.includes('可离线安装'))throw Error('Unexpected login after logout')
  click(devices,'devices')
  root.render(null)
  await wait(()=>!find(devices),'close installer')
  showInstaller(false)
  await wait(()=>find('安装到手表'),'open after restarting without Mac')
  find('安装到手表').click()
  await wait(()=>primary()===devices&&!find('在手表上打开')&&!find(login),'offline install before Mac pairing')
  click(devices,'devices')
  click(sync,'sync')
  click(forget,'forget')
  if(!find(devices)||find(login))throw Error('Removal before native confirmation')
  change({count:0,saved:false,storedCount:0})
  await wait(()=>primary()===login&&![devices,sync,logout,forget].some(find),'removed local devices')
  change({storageError:true})
  await wait(()=>primary()==='重新读取本地手表'&&find(forget)&&document.querySelector('.s3StorageError'),'unreadable local devices')
  if(find(devices)||find(logout)||document.body.textContent.includes('可离线安装'))throw Error('Invalid records treated as usable')
  click('重新读取本地手表','devices')
  click(forget,'forget')
  change({storageError:false})
  await wait(()=>!find(forget)&&!document.querySelector('.s3StorageError'),'recovered from storage error')
  click(login,'login')
  change({synced:true,count:1,saved:true,storedCount:1})
  await wait(()=>primary()===devices&&find(logout)&&find(forget),'signed in with local devices')
  click(devices,'devices')
  click(forget,'forget')
  change({synced:false,count:0,saved:false,storedCount:0})
  await wait(()=>primary()===login&&!find(forget)&&!find(logout),'removal closes current session')
  click(login,'login')
  change({synced:true,count:1})
  await wait(()=>find(logout)&&!find(forget),'session without local devices')
  click(logout,'logout')
  change({synced:false,count:0})
  await wait(()=>primary()===login&&!find(sync)&&!find(logout),'sign out without local devices')
  root.unmount()
}

await runWebFixture(process.argv[2],'xiaomi-phone',[
  "import {createElement as h} from 'react'",
  "import {createRoot} from 'react-dom/client'",
  "import styles from './mobile.css?inline'",
  "document.head.appendChild(Object.assign(document.createElement('style'),{textContent:styles}))",
  "Object.defineProperty(navigator,'userAgent',{value:'SwitchlyAndroid/0.38.0'})",
  "window.check=Promise.all([import('./transport'),import('./WatchHandoff'),import('./Accounts'),import('./Android')])",
  ".then(([{client},{WatchHandoff},{AccountPage},{WatchInstall}])=>("+exercise.toString()+")({h,createRoot,client,WatchHandoff,AccountPage,WatchInstall}))"
].join('\n'))
console.log('S3 WebView handoff, Xiaomi sync, offline installation, local removal and recovery states passed')
