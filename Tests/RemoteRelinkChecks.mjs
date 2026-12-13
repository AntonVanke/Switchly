import assert from 'node:assert/strict'
import {spawn} from 'node:child_process'
import {once} from 'node:events'
import {mkdtemp,readFile,writeFile,rm} from 'node:fs/promises'
import {stripTypeScriptTypes} from 'node:module'
import {createServer} from 'node:net'
import {tmpdir} from 'node:os'
import {join} from 'node:path'

// Runs in an isolated Chromium profile served by the loopback relay and RemoteWireChecks.
async function checks(){
  const {client}=await import('/transport.js')
  const check=(condition,label)=>{if(!condition)throw Error(label)}
  const reject=async(action,label)=>{
    try{await action()}catch{return}
    throw Error(label)
  }
  const ready=async()=>{
    for(let i=0;i<100&&client.status!=='online';i++)await new Promise(resolve=>setTimeout(resolve,50))
    check(client.status==='online','handshake')
  }
  const original='ff'.repeat(32)
  const key=Array.from({length:32},(_,i)=>i.toString(16).padStart(2,'0')).join('')
  const link=location.origin+'/#relink='+key
  const signal=new AbortController().signal
  await client.pair('#pair='+original)
  const before=client.local
  const thread=crypto.randomUUID()
  const attachment=new File([new Uint8Array(1048621)],'图片.png',{type:'image/png'})
  const draft={text:'新草稿',files:[attachment],outgoing:{
    state:'sending',text:'上一条消息',route:'steer',files:[new File(['内容'],'附件.txt')],id:crypto.randomUUID()
  }}
  await before.save(thread,draft)
  await before.save('new:',{text:'未发送',files:[]})
  await before.rememberEditor({id:thread,title:'测试'})
  await before.remember('@threads',[{id:thread,title:'历史',state:'idle'}])
  await before.remember(thread,{state:'idle',items:[{kind:'assistant',text:'已缓存'}]})
  await before.cacheImage('image','图片缓存')
  await reject(()=>client.pair('#pair='+key),'unconfirmed replacement')
  await reject(()=>client.relink('https://other.example/#relink='+key,signal),'another origin')
  await reject(()=>client.relink('#pair='+key,signal),'ordinary QR')
  await reject(()=>client.relink('#relink='+'aa'.repeat(32),AbortSignal.timeout(160)),'expired QR')
  let pending
  client.subscribe(e=>{if(e.event==='relink')pending=e.link})
  location.hash='#relink='+key
  await client.connect()
  check(location.hash===''&&pending==='#relink='+key,'link confirmation')
  check(client.local.id===before.id&&(await client.local.draft(thread)).text==='新草稿','preserve original')
  await client.relink(link,signal)
  await ready()
  check(client.local.id!==before.id&&client.local.vault.id===before.id,'rotate pairing only')
  check(!client.local.vault.key.extractable,'local vault')
  check((await client.request('echo',{n:1})).n===1,'new connection')
  await client.connect()
  await ready()
  const restored=await client.local.lastEditor()
  check(restored.name===thread&&restored.draft.text==='新草稿','editor')
  const {files,outgoing}=restored.draft
  check(files[0].size===attachment.size&&files[0].name===attachment.name,'chunked attachment')
  check(outgoing.relinked&&outgoing.state==='uncertain'&&await outgoing.files[0].text()==='内容','manual reconciliation')
  check((await client.local.draft('new:')).text==='未发送','another draft')
  check((await client.local.recentPage(thread)).value.items[0].text==='已缓存','cached history')
  check((await client.local.recentThreads()).value[0].title==='历史','thread list')
  check(await client.local.image('image')==='图片缓存','image cache')
  await client.unpair()
  await client.connect()
  check(client.status==='unpaired'&&!(await indexedDB.databases()).some(d=>d.name.startsWith('switchly-local-')),'explicit unpair')
}

const [relay,wire,electron]=process.argv.slice(2)
assert.ok(relay&&wire&&electron,'Provide the relay, RemoteWireChecks and Electron executable paths')
const root=await mkdtemp(join(tmpdir(),'switchly-relink-'))
const portProbe=createServer().listen(0,'127.0.0.1')
await once(portProbe,'listening')
const port=portProbe.address().port
await new Promise(resolve=>portProbe.close(resolve))
const host='127.0.0.1:'+port
const workers=[]
try{
  for(const name of ['transport','storage','history','sendMode']){
    const source=await readFile(new URL('../Remote/web/src/'+name+'.ts',import.meta.url),'utf8')
    await writeFile(join(root,name+'.js'),stripTypeScriptTypes(source).replaceAll(".ts'",".js'"))
  }
  await writeFile(join(root,'index.html'),'<!doctype html><meta charset="utf-8">')
  await writeFile(join(root,'checks.js'),'export default ('+checks.toString()+')()')
  const entry=join(root,'verify.cjs')
  await writeFile(entry,[
    "const {app,BrowserWindow}=require('electron')",
    "app.setPath('userData',__dirname+'/profile')",
    "app.dock?.hide()",
    "app.whenReady().then(async()=>{",
    "  const win=new BrowserWindow({show:false,webPreferences:{partition:'fixture',backgroundThrottling:false}})",
    "  await win.loadURL('http://"+host+"/')",
    "  await win.webContents.executeJavaScript(\"import('/checks.js').then(m=>m.default)\")",
    "  app.exit(0)",
    "}).catch(e=>{console.error(e);app.exit(1)})",
    "setTimeout(()=>app.exit(2),26000)"
  ].join('\n'))
  workers.push(spawn(relay,[],{env:{...process.env,SWITCHLY_ADDR:host,SWITCHLY_PUBLIC:root,SWITCHLY_DOMAIN:host,SWITCHLY_MAC_TOKEN:''}}))
  for(let i=0;i<60;i++){
    if((await fetch('http://'+host+'/healthz').catch(()=>{}))?.ok)break
    await new Promise(resolve=>setTimeout(resolve,50))
  }
  workers.push(spawn(wire,[String(port)]))
  const phone=spawn(electron,[entry],{stdio:'inherit'})
  workers.push(phone)
  const [exit]=await once(phone,'exit')
  assert.equal(exit,0)
  console.log('Relink, encrypted drafts, image cache, reconnect and explicit deletion passed')
}finally{
  for(const worker of workers)if(worker.exitCode===null)worker.kill()
  await rm(root,{recursive:true,force:true})
}
