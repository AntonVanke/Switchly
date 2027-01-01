import {runWebFixture} from './RemoteWebFixture.mjs'

async function exercise({h,createRoot,WatchHandoff,AccountPage,client}){
  const root=createRoot(document.body.appendChild(document.createElement('main')))
  const wait=async(condition,label)=>{
    for(let i=0;i<80;i++){
      if(condition())return
      await new Promise(done=>setTimeout(done,25))
    }
    throw Error('Watch handoff: '+label)
  }
  const banner=()=>document.querySelector('.watchHandoff')
  const button=()=>document.querySelector('.watchHandoff .link')
  const thread={id:crypto.randomUUID(),title:'同名对话',project:'正确项目',projectId:'expected'}
  let latest,opened,consumed=0,switched=0
  const request=(kind,remainingMs=300000)=>({id:crypto.randomUUID(),kind,remainingMs})
  const refresh=()=>client.emit({event:'handoff'})
  const users={
    value:{accountActions:true,resumeEnabled:true,accounts:[
      {id:1,current:true,name:'Studio',plan:'20X',authorized:true,quotas:{}},
      {id:2,current:false,name:'Work',plan:'Plus',authorized:true,quotas:{}}
    ]},
    run:()=>{switched++}
  }
  client.request=async(method,args)=>{
    if(method==='handoff.current')return latest||{}
    if(method!=='handoff.consume')throw Error('Unexpected method: '+method)
    if(args.id!==latest?.id)throw Error('Expired')
    consumed++
    const kind=latest.kind
    latest=undefined
    refresh()
    if(args.dismiss)return {}
    return kind==='thread'?{thread}:{accountId:2}
  }
  const render=(online,account)=>root.render(h('div',null,
    h(WatchHandoff,{online,alerts:false,openThread:t=>{opened=t},openAccount:id=>render(true,id)}),
    account&&h(AccountPage,{users,online,wide:false,initial:account,showStats:()=>{}})
  ))
  latest=request('thread')
  render(true)
  await wait(button,'incoming request missing')
  if(opened||consumed)throw Error('A request was accepted without user input')
  button().click()
  await wait(()=>opened?.id===thread.id&&!banner(),'exact conversation not opened')
  if(opened.projectId!==thread.projectId)throw Error('Project mismatch')
  latest=request('thread')
  refresh()
  await wait(button,'dismissible request missing')
  document.querySelector('[aria-label="忽略手表请求"]').click()
  await wait(()=>!banner()&&consumed===2,'dismissal did not clear')
  latest=request('account',120)
  refresh()
  await wait(button,'expiring request missing')
  await wait(()=>!banner(),'request did not expire')
  if(consumed!==2)throw Error('Expired request consumed')
  render(false)
  await new Promise(done=>setTimeout(done,50))
  latest=request('account')
  render(true)
  await wait(button,'reconnect did not fetch the newest request')
  button().click()
  await wait(()=>document.querySelector('dialog[open]')?.textContent.includes('Work'),'wrong account')
  if(switched||consumed!==3)throw Error('Unconfirmed account switch or duplicate consumption')
  const option=[...document.querySelectorAll('dialog button')].find(b=>b.textContent==='仅切换账号')
  option.click()
  if(switched!==1)throw Error('Manual switch did not issue a request')
  root.unmount()
}

await runWebFixture(process.argv[2],'watch-handoff',[
  "import {createElement as h} from 'react'",
  "import {createRoot} from 'react-dom/client'",
  "import {WatchHandoff} from './WatchHandoff'",
  "import {AccountPage} from './Accounts'",
  "import {client} from './transport'",
  'window.check=('+exercise.toString()+')({h,createRoot,WatchHandoff,AccountPage,client})'
].join('\n'))
console.log('Handoff foreground, dismissal, expiration, reconnect, project matching and manual account confirmation passed')
