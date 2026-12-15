import {runWebFixture} from './RemoteWebFixture.mjs'

async function exercise({client,h,createRoot,NewChat,Conversations,editorKey}){
  const sleep=ms=>new Promise(resolve=>setTimeout(resolve,ms))
  const expect=(ok,message)=>{if(!ok)throw Error(message)}
  const until=async(test,message)=>{
    for(let i=0;i<100;i++){if(test())return;await sleep(30)}
    throw Error(message+' '+document.body.textContent.slice(0,100)+' '+query('input')?.value)
  }
  const query=s=>document.querySelector(s)
  const button=name=>[...document.querySelectorAll('button')].find(x=>x.textContent.startsWith(name))
  const type=(s,text)=>{
    const input=query(s)
    Object.getOwnPropertyDescriptor(HTMLInputElement.prototype,'value').set.call(input,text)
    input.dispatchEvent(new Event('input',{bubbles:true}))
  }
  const projects=[{id:'a',name:'A',cwd:'/dev/shared'},{id:'b',name:'空项目'},{id:'c',name:'同目录',cwd:'/dev/shared'},
    {id:'d',name:'同名',issue:'请先重命名'}]
  const requests=[],opened=[]
  client.request=async(method,params)=>{
    requests.push({method,params})
    if(method==='projects')return {projects:[...projects]}
    if(method==='createProject'){
      const project={id:'create-'+projects.length,name:params.name}
      projects.push(project)
      await sleep(85)
      if(params.name==='延迟确认')throw Error('回复丢失')
      return {project}
    }
    throw Error('Unexpected request '+method)
  }
  const root=createRoot(document.body.appendChild(document.createElement('main')))
  const open=x=>opened.push(x)
  const render=async key=>{
    const before=requests.length
    root.render(h(NewChat,{key,online:true,open,close:()=>{},refresh:()=>{},projects:[],rows:[]}))
    await until(()=>requests.length>before&&button('空项目')&&!button('新建项目')?.disabled,'Missing project outside the first page')
  }
  await render('new')
  expect(button('同名').disabled,'Ambiguous project selectable')
  type('[type=search]','空项')
  await until(()=>!button('同目录'),'Search did not filter projects')
  button('空项目').click()
  expect(opened.at(-1).projectId==='b'&&!opened.at(-1).cwd,'Pathless selection lost')
  expect(editorKey(opened.at(-1))!==editorKey({id:'',project:''}),'Pathless project shared a draft')
  expect(editorKey({id:'',cwd:'/dev/shared',projectId:'a'})!==editorKey({id:'',cwd:'/dev/shared',projectId:'c'}),'Two projects shared drafts')
  await render('create')
  button('未归入项目').click()
  expect(!opened.at(-1).projectId&&!opened.at(-1).cwd,'Unassigned inherited project')
  const start=async()=>{
    button('新建项目').click()
    await until(()=>query('[aria-label="项目名称"]'),'Missing name')
  }
  await start()
  for(const value of ['  ','../escape','A',' 空项目 ','a:b','a\\b','a\u202eb']){
    type('[aria-label="项目名称"]',value)
    await sleep(35)
    expect(query('button[type=submit]').disabled,'Invalid name accepted '+value)
  }
  type('[aria-label="项目名称"]','  研究 👩‍💻  ')
  await until(()=>!query('button[type=submit]').disabled,'Valid name disabled')
  query('button[type=submit]').click()
  query('button[type=submit]').click()
  await until(()=>opened.at(-1).project==='研究 👩‍💻','Did not open newly confirmed project')
  expect(opened.at(-1).projectId==='create-4'&&requests.filter(x=>x.method==='createProject').length===1,'Duplicate create or wrong id')
  await render('race')
  await start()
  type('[aria-label="项目名称"]','延迟确认')
  await until(()=>!query('button[type=submit]').disabled,'Cannot start pending project')
  query('button[type=submit]').click()
  await until(()=>opened.at(-1).project==='延迟确认','Dropped receipt not reconciled via project list')
  expect(requests.filter(x=>x.method==='createProject').length===2,'Replayed project creation')
  root.render(h(Conversations,{open,online:true,create:()=>{},list:{rows:[],projects}}))
  await until(()=>query('button[aria-label="新建对话 空项目"]'),'Empty project not on phone home')
  query('button[aria-label="新建对话 空项目"]').click()
  expect(opened.at(-1).projectId==='b','Project + did not open corresponding empty project')
  expect(requests.every(x=>['projects','createProject'].includes(x.method)),'Unrelated command issued')
  root.unmount()
}
await runWebFixture(process.argv[2],'new-chat',[
  "import {createElement as h} from 'react'",
  "import {createRoot} from 'react-dom/client'",
  "import {NewChat} from './NewChat'",
  "import {Conversations} from './Conversations'",
  "import {editorKey} from './storage'",
  "import {client} from './transport'",
  'window.check=('+exercise.toString()+')({client,h,createRoot,NewChat,Conversations,editorKey})'
].join('\n'))
console.log('Project search, empty projects, new chat, separate drafts, name validation, double tap and lost project receipt passed')
