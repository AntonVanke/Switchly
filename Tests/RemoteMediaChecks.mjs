import {runWebFixture} from './RemoteWebFixture.mjs'

// Exercise the real gallery, blob URLs and Chromium decoder with synthetic bytes.
async function exercise({client,h,createRoot,ThreadMedia,Gallery}){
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
  root.unmount()
}

await runWebFixture(process.argv[2],'media',[
  "import {createElement as h} from 'react'",
  "import {createRoot} from 'react-dom/client'",
  "import {ThreadMedia,Gallery} from './Media'",
  "import {client} from './transport'",
  'window.check=('+exercise.toString()+')({client,h,createRoot,ThreadMedia,Gallery})'
].join('\n'))
console.log('Delayed, missing, corrupt, offline and tap-to-view image checks passed')
