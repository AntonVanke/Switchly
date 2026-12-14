import assert from 'node:assert/strict'
import {spawn} from 'node:child_process'
import {once} from 'node:events'
import {mkdtemp,rm,writeFile} from 'node:fs/promises'
import {createRequire} from 'node:module'
import {tmpdir} from 'node:os'
import {join} from 'node:path'
import {fileURLToPath} from 'node:url'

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

const electron=process.argv[2]
assert.ok(electron,'Provide an Electron executable')
const web=fileURLToPath(new URL('../Remote/web/',import.meta.url))
const {build}=await import(createRequire(join(web,'package.json')).resolve('vite'))
const temp=await mkdtemp(join(tmpdir(),'switchly-media-'))
try{
  const entry=join(web,'src','media-checks.ts')
  const source=[
    "import {createElement as h} from 'react'",
    "import {createRoot} from 'react-dom/client'",
    "import {ThreadMedia,Gallery} from './Media'",
    "import {client} from './transport'",
    'window.check=('+exercise.toString()+')({client,h,createRoot,ThreadMedia,Gallery})'
  ].join('\n')
  await build({root:web,configFile:false,publicDir:false,logLevel:'error',
    define:{'process.env.NODE_ENV':'"production"'},
    plugins:[{name:'test-entry',resolveId(id){if(id===entry)return entry},load(id){if(id===entry)return source}}],
    build:{outDir:temp,emptyOutDir:false,lib:{entry,name:'Checks',formats:['iife'],fileName:()=>'test.js'}}})
  await writeFile(join(temp,'index.html'),'<body><script src="test.js"></script>')
  const main=join(temp,'test.cjs')
  await writeFile(main,[
    "const {app,BrowserWindow}=require('electron')",
    "app.setPath('userData',__dirname+'/profile')",
    "app.dock?.hide()",
    "app.whenReady().then(async()=>{",
    " const w=new BrowserWindow({show:false,webPreferences:{backgroundThrottling:false}})",
    " await w.loadFile(__dirname+'/index.html')",
    " await w.webContents.executeJavaScript('window.check||Promise.reject(Error(\\'missing test\\'))')",
    " app.exit(0)",
    "}).catch(e=>{console.error(e);app.exit(1)})",
    "setTimeout(()=>app.exit(2),18000)"
  ].join('\n'))
  const [status]=await once(spawn(electron,[main,'--disable-background-networking'],{stdio:'inherit'}),'exit')
  assert.equal(status,0)
  console.log('Delayed, missing, corrupt, offline and tap-to-view image checks passed')
}finally{await rm(temp,{recursive:true,force:true})}
