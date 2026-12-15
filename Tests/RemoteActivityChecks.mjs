import {runWebFixture} from './RemoteWebFixture.mjs'

async function exercise({client,h,createRoot,Chat,HistoryCache}){
  const sleep=ms=>new Promise(resolve=>setTimeout(resolve,ms))
  const wait=async(test,message)=>{
    for(let i=0;i<80;i++){if(test())return;await sleep(30)}
    throw Error(message)
  }
  const query=selector=>document.querySelector(selector)
  const newChat=createRoot(document.body.appendChild(document.createElement('main')))
  const command=(id,turnId)=>({kind:'activity',id,turnId,text:'已完成',category:'command',detail:id})
  const user=(id,turnId)=>({kind:'user',id,text:id,turnId})
  const first=user('first prompt','older')
  const second=user('latest prompt','now')
  const items=[first,command('private-older','older'),second,command('current-one','now'),
    {kind:'assistant',text:'progress',id:'answer',turnId:'now'},user('steering','now'),command('current-two','now')]
  const cache=new HistoryCache()
  function render(id,rows,turn){
    const page={items:rows,state:'idle',lastTurnId:turn,durationMs:5000,model:'fixture-model'}
    cache.put(id,page)
    const noop=()=>{}
    newChat.render(h(Chat,{key:id,cache,mode:'follow',online:false,offline:false,connection:'',host:'local',
      target:{id,title:'conversation',snippet:'original thread summary',project:''},draft:{text:'',files:[]},open:noop,back:noop,
      refresh:noop,change:noop,toggleSidebar:noop,device:noop,accounts:noop,usage:noop}))
  }
  const check=async(el,yes,no)=>{
    el.click()
    await wait(()=>query('dialog[open]'),'no details sheet')
    const text=query('dialog').textContent
    for(const label of no)if(text.includes(label))throw Error('details leaked '+label)
    for(const label of yes)if(!text.includes(label))throw Error('details missing '+label+' in '+text.slice(0,120))
    query('dialog [aria-label="关闭"]').click()
    await wait(()=>!query('dialog'),'sheet not dismissed')
  }
  render('one',items,'now')
  await wait(()=>query('.feedLog>.activity'),'no chat')
  await check(query('.chatHead .grow'),['current-one','current-two','latest prompt'],['private-older','original thread summary'])
  const blocks=()=>document.querySelectorAll('.activityGroup .activity')
  await check(blocks()[0],['private-older','first prompt'],['current-one','current-two','fixture-model','latest prompt'])
  await check(blocks()[1],['current-one'],['private-older','current-two'])
  await check(blocks()[2],['current-two'],['private-older','current-one'])
  await check(query('.feedLog>.activity'),['current-one','current-two'],['private-older'])
  render('two',[first,command('prior','older'),second],'now')
  await wait(()=>blocks().length===1,'new turn')
  await check(query('.chatHead .grow'),['暂无活动记录'],['prior','first prompt'])
  render('three',[command('prior','older'),command('latest','now')],'now')
  await wait(()=>blocks().length===2,'merged turns across a page boundary')
  await check(blocks()[1],['latest'],['prior'])
  render('legacy',[user('u1'),command('older-task'),user('u2'),command('latest-task')])
  await wait(()=>query('.feedLog').textContent.includes('u2'),'legacy rows')
  await check(query('.chatHead .grow'),['latest-task'],['older-task'])
  newChat.unmount()
}

await runWebFixture(process.argv[2],'activity',[
  "import {createElement as h} from 'react'",
  "import {createRoot} from 'react-dom/client'",
  "import {Chat} from './Chat'",
  "import {HistoryCache} from './data'",
  "import {client} from './transport'",
  'window.check=('+exercise.toString()+')({client,h,createRoot,Chat,HistoryCache})'
].join('\n'))
console.log('Activity details scoped to the selected run, turn, page boundary and legacy cache passed')
