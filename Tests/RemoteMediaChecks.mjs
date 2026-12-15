import {runWebFixture} from './RemoteWebFixture.mjs'

// Exercise the real gallery, blob URLs and Chromium decoder with synthetic bytes.
async function exercise({client,h,createRoot,ThreadMedia,Gallery,Message,Chat,HistoryCache}){
  const root=createRoot(document.body.appendChild(document.createElement('main')))
  const sleep=ms=>new Promise(resolve=>setTimeout(resolve,ms))
  const wait=async(check,name)=>{
    for(let n=0;n<100;n++){
      if(check())return
      await sleep(50)
    }
    throw Error(name)
  }
  const png=document.createElement('canvas').toDataURL()
  const broken='data:image/png;base64,AQIDBA=='
  const counts=new Map(),cache=new Map()
  const key=(thread,id)=>'hd/'+JSON.stringify([thread,'user/'+id+'/0'])
  client.local={image:async k=>cache.get(k),cacheImage:async(k,src)=>cache.set(k,src)}
  client.request=async(method,{key,full})=>{
    if(method!=='resource')throw Error('Only resource reads are allowed')
    const n=(counts.get(key)||0)+1
    counts.set(key,n)
    if(key==='unavailable'||key==='delayed'&&n===1)throw Error('unavailable')
    if(key==='tap'&&!full)return {tap:true}
    return {src:png,imageVersion:2}
  }
  const show=(thread,keys)=>{
    const files=keys.map(resource=>({name:resource,resource,picture:'user/'+resource+'/0'}))
    const items=files.map(file=>({id:file.name,kind:'user',attachments:[file]}))
    root.render(h(ThreadMedia,{thread,items,online:client.status==='online'},h(Gallery,{files})))
  }
  const button=name=>document.querySelector('.imageBtn[aria-label="'+name+'"]')
  const visible=name=>button(name)?.querySelector('img')?.naturalWidth>0
  client.set('online')
  cache.set(key('a','badCache'),broken)
  show('a',['delayed','unavailable','badCache','tap'])
  await wait(()=>visible('delayed')&&visible('badCache')&&button('unavailable')?.textContent.includes('重试'),'thumbnail recovery')
  await sleep(500)
  if(counts.get('delayed')!==2||counts.get('unavailable')!==3||counts.get('badCache')!==1)throw Error('retry count')
  if(!button('tap').textContent.includes('查看图片')||counts.get('tap')!==1)throw Error('unexpected original request')
  button('tap').click()
  await wait(()=>document.querySelector('dialog img')?.naturalWidth>0,'full picture')
  document.querySelector('dialog button[aria-label="关闭"]').click()
  await wait(()=>visible('tap'),'thumbnail after original')
  client.set('offline')
  cache.set(key('b','fromDisk'),broken)
  show('b',['fromDisk'])
  await wait(()=>button('fromDisk')?.textContent.includes('重试'),'offline invalid cache')
  if(counts.has('fromDisk'))throw Error('offline fetch')
  client.set('online')
  show('b',['fromDisk'])
  await wait(()=>visible('fromDisk'),'reconnected invalid cache')
  if(counts.get('fromDisk')!==1||cache.get(key('b','fromDisk'))!==png)throw Error('cache repair')
  const key1=crypto.randomUUID(),key2=crypto.randomUUID()
  const svg='data:image/svg+xml;base64,'+btoa('<svg viewBox="0 0 12 12" xmlns="http://www.w3.org/2000/svg"><circle cx="6" cy="6" r="6"/></svg>')
  const item={id:'pelican',kind:'assistant',
    text:'![成品](switchly-image:'+key1+')\n\n**[Download SVG](switchly-file:'+key2+')** · [PNG preview](switchly-file:'+key1+') [外部文件](/private/other.png)'}
  const calls=[]
  client.request=async(method,{threadId,key,full})=>{
    if(method!=='resource'||threadId!=='c'||![key1,key2].includes(key))throw Error('unexpected request')
    calls.push([key,full])
    return {src:key===key2?svg:png,imageVersion:2,filename:key===key2?'画.svg':'画.png'}
  }
  root.render(h(ThreadMedia,{thread:'c',items:[item],online:true},h(Message,{item})))
  await wait(()=>visible('成品'),'independent reply image')
  if(calls.length!==1||calls[0][0]!==key1||calls[0][1])throw Error('unexpected link prefetch')
  const links=document.querySelectorAll('.response .imageLink')
  if(links.length!==2||document.querySelector('.response a[href^="/private"]'))throw Error('image links')
  for(const [index,mime,name] of [[0,'image/svg+xml','画.svg'],[1,'image/png','画.png']]){
    links[index].click()
    await wait(()=>document.querySelector('dialog img')?.naturalWidth>0&&document.querySelector('dialog [aria-label="保存原图"]'),'linked image viewer')
    const preview=await fetch(document.querySelector('dialog img').src)
    if(preview.headers.get('Content-Type')!==mime||document.querySelector('dialog header .txt').textContent!==name)throw Error('original format')
    const click=HTMLAnchorElement.prototype.click
    let saved
    HTMLAnchorElement.prototype.click=function(){saved={name:this.download,path:this.href}}
    try{document.querySelector('dialog [aria-label="保存原图"]').click()}finally{HTMLAnchorElement.prototype.click=click}
    if(saved?.name!==name||!saved.path.startsWith('blob:'))throw Error('download')
    document.querySelector('dialog button[aria-label="关闭"]').click()
    await wait(()=>!document.querySelector('dialog'),'viewer closed')
  }
  // A cached image may grow between scrollEnd() and the browser dispatching
  // the corresponding scroll event. Reading earlier lines must still win.
  const style=document.head.appendChild(document.createElement('style'))
  style.textContent='.feed{height:320px;overflow-y:auto;overflow-anchor:none}.feedLog{min-height:1500px}'
  client.set('offline')
  client.local=undefined
  const history=new HistoryCache()
  history.put('cached',{threadId:'cached',state:'idle',items:[{id:'page',kind:'assistant',text:'test'}]})
  const noop=()=>{}
  root.render(h(Chat,{target:{id:'cached',title:'test'},cache:history,draft:{text:'',files:[]},online:false,
    offline:true,mode:'follow',open:noop,back:noop,refresh:noop,change:noop,accounts:noop,usage:noop}))
  const feed=()=>document.querySelector('.feed')
  const atEnd=()=>feed()&&feed().scrollTop>0&&feed().scrollHeight-feed().clientHeight-feed().scrollTop<2
  await wait(atEnd,'initial scroll')
  const log=feed().querySelector('.feedLog')
  log.style.minHeight='2150px'
  feed().dispatchEvent(new Event('scroll'))
  await wait(atEnd,'cached image pushed the links below the composer')
  feed().scrollTop=360
  feed().dispatchEvent(new Event('scroll'))
  log.style.minHeight='2600px'
  await sleep(180)
  if(feed().scrollTop!==360)throw Error('image interrupted manual scrolling')
  root.unmount()
}

await runWebFixture(process.argv[2],'media',[
  "import {createElement as h} from 'react'",
  "import {createRoot} from 'react-dom/client'",
  "import {ThreadMedia,Gallery} from './Media'",
  "import {Message} from './Items'",
  "import {Chat} from './Chat'",
  "import {HistoryCache} from './data'",
  "import {client} from './transport'",
  'window.check=('+exercise.toString()+')({client,h,createRoot,ThreadMedia,Gallery,Message,Chat,HistoryCache})'
].join('\n'))
console.log('Delayed, missing, corrupt, offline and tap-to-view images, inline replies and SVG/PNG file links passed')
