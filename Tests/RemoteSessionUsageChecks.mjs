import {runWebFixture} from './RemoteWebFixture.mjs'

async function exercise({client,h,createRoot,SessionUsage}){
  const pause=ms=>new Promise(resolve=>setTimeout(resolve,ms))
  const host=document.body.appendChild(document.createElement('div'))
  const root=createRoot(host)
  let resolve,reject,reads=0
  client.request=method=>{
    if(method!=='sessionUsage')throw Error(method)
    reads++
    return new Promise((ok,fail)=>{resolve=ok;reject=fail})
  }
  const show=(online,supported=true,connection='正在重连')=>root.render(
    h('main',{className:'base homeScreen',style:{height:'535px',width:'360px',flex:'none'}},
      h('div',{className:'heading dashHead'},'仪表盘 · 会话'),
      h(SessionUsage,{online,supported,connection}),
      h('nav',{className:'tabs'},h('button',null,'仪表盘'))))
  const expect=async(text)=>{
    for(let i=0;i<90&&!host.textContent.includes(text);i++)await pause(20)
    if(!host.textContent.includes(text))throw Error('Missing '+text+' in '+host.textContent)
    const home=host.querySelector('main'),tabs=host.querySelector('nav')
    for(const width of [320,384,739]){
      home.style.width=width+'px'
      const gap=home.getBoundingClientRect().bottom-tabs.getBoundingClientRect().bottom
      if(Math.abs(gap)>1)throw Error(text+': bottom navigation displaced '+gap+'px')
      if(home.scrollWidth>width+1)throw Error(text+': overflow')
    }
  }
  show(false,true,'等待 Mac 上线')
  await expect('等待 Mac 上线')
  show(false)
  await expect('正在重连')
  show(true,false)
  await expect('请将 Mac')
  if(reads)throw Error('unexpected offline request')
  show(true)
  await expect('正在统计')
  while(!reads)await pause(20)
  reject(Error('统计失败'))
  await expect('重试')
  ;[...host.querySelectorAll('button')].find(b=>b.textContent==='重试').click()
  while(reads<2)await pause(20)
  resolve({today:'2026-12-15',revision:'a',sessions:[],partial:false})
  await expect('暂无会话用量')
  show(false)
  await expect('正在重连')
  if(!host.textContent.includes('暂无会话用量'))throw Error('Lost report on disconnect')
  show(true)
  while(reads<3)await pause(20)
  resolve({today:'2026-12-15',revision:'b',sessions:[{id:'test',project:'测试',title:'排队示例',
    turns:[{id:'one',title:'第一条',day:'2026-12-15',timestamp:1797300000,tokens:300}]}],partial:false})
  await expect('排队示例')
  if(host.textContent.includes('正在重连'))throw Error('Stale connection hint')
  root.unmount()
}

await runWebFixture(process.argv[2],'session-web',[
  "import {createElement as h} from 'react'",
  "import {createRoot} from 'react-dom/client'",
  "import {SessionUsage} from './SessionUsage'",
  "import {client} from './transport'",
  "import base from './mobile.css?inline'",
  "import session from './session.css?inline'",
  "import motion from './motion.css?inline'",
  "import fold from './fold.css?inline'",
  "document.head.appendChild(document.createElement('style')).textContent=[session,base,motion,fold].join('\\n')",
  'window.check=('+exercise.toString()+')({client,h,createRoot,SessionUsage})'
].join('\n'))
console.log('Session dashboard tabs anchored during offline, connecting, unsupported, loading, retry, empty, cached and recovered reports')
