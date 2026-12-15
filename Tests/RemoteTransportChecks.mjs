import { strict as assert } from 'node:assert'
import { client, openRecent } from '../Remote/web/src/transport.ts'

const port=Number(process.argv[2])
assert.ok(port>0 && port<65536)
const link = new URL('http://127.0.0.1:'+port+'/#pair='+Buffer.from(Array.from({length:32},(_,i)=>i)).toString('hex'))
globalThis.window=globalThis
globalThis.location=link
globalThis.history={replaceState(){ link.hash='' }}
let key
globalThis.indexedDB={open(name){
  if(name!=='switchly-device')throw new Error('cache unavailable')
  const db={close(){},transaction(){
    const tx={objectStore:()=>({
      get(){return {result:key}},put(v){key=v;return {}},delete(){key=null;return {}}
    })}
    queueMicrotask(()=>tx.oncomplete())
    return tx
  }}
  const op={result:db}
  queueMicrotask(()=>op.onsuccess())
  return op
}}
let notifications=0
client.subscribe(e=>{if(e.event==='thread') notifications++})
const wait=async()=>{
  for(let i=0;i<100;i++){
    if(client.status==='online')return
    await new Promise(resolve=>setTimeout(resolve,100))
  }
  throw new Error('Connection timed out in state '+client.status)
}
try{
  await client.connect()
  await wait()
  assert.equal(key.extractable,false)
  assert.equal(link.hash,'')
  const payload={text:'测试',data:'A'.repeat(2**20)}
  assert.deepEqual(await client.request('echo',payload),payload)
  const tests=Array.from({length:8},(_,i)=>({index:i}))
  assert.deepEqual(await Promise.all(tests.map(x=>client.request('echo',x))),tests)
  assert.equal(notifications,9)
  const answer={requestId:'test/options',clientAnswerId:crypto.randomUUID(),answers:{0:['😴 睡到自然醒']}}
  const receipt=(ticket=answer.clientAnswerId)=>client.request('answerStatus',{clientAnswerId:ticket})
  assert.deepEqual(await receipt(),{unknown:true})
  const disconnected=assert.rejects(client.request('answer',answer),/连接已断开/)
  await new Promise(resolve=>setTimeout(resolve,120))
  assert.deepEqual(await receipt(),{pending:true})
  client.disconnect()
  await disconnected
  await new Promise(resolve=>setTimeout(resolve,800))
  await client.connect()
  await wait()
  const confirmed={threadId:'test',requestId:answer.requestId,answers:1}
  assert.deepEqual(await receipt(),confirmed)
  assert.deepEqual(await client.request('answer',answer),confirmed)
  assert.deepEqual(await client.request('sendStatus',{clientMessageId:answer.clientAnswerId}),{unknown:true})
  const delayed={...answer,requestId:'test/delayed',clientAnswerId:crypto.randomUUID()}
  await assert.rejects(client.request('answer',delayed),/checking/)
  assert.deepEqual(await receipt(delayed.clientAnswerId),{...confirmed,requestId:delayed.requestId,answers:2})
  const expired={...answer,requestId:'test/expired',clientAnswerId:crypto.randomUUID()}
  await assert.rejects(client.request('answer',expired),/expired/)
  assert.deepEqual(await receipt(expired.clientAnswerId),{failed:'expired'})
  console.log('Answer accepted once across disconnect, late proof, expired cards and separate receipt IDs passed')
  const message={clientMessageId:crypto.randomUUID(),text:'断线前只发送一次'}
  const status=()=>client.request('sendStatus',{clientMessageId:message.clientMessageId})
  assert.deepEqual(await status(),{unknown:true})
  const waiting=assert.rejects(client.request('send',message),/连接已断开/)
  await new Promise(resolve=>setTimeout(resolve,120))
  assert.deepEqual(await status(),{pending:true})
  client.disconnect()
  await waiting
  await new Promise(resolve=>setTimeout(resolve,800))
  await client.connect()
  await wait()
  const accepted={threadId:'test',submissions:1}
  assert.deepEqual(await status(),accepted)
  assert.deepEqual(await client.request('send',message),accepted)
  const denied={clientMessageId:crypto.randomUUID(),reject:true}
  await assert.rejects(client.request('send',denied),/rejected/)
  assert.deepEqual(await client.request('sendStatus',denied),{failed:'rejected'})
  console.log('A disconnected send finished once, its receipt survived reconnect, and rejection was explicit')
  const threadId='3371755e-31b5-4725-a1d2-e647ebaca89f'
  const data={threads:[{id:threadId,title:'模型',state:'idle',project:'示例',cwd:'private'}]}
  await client.request('threads',data)
  await client.request('thread',{threadId,items:[
    {id:'1',kind:'assistant',text:'已缓存',attachments:[{resource:'private'}]},
    {id:'2',kind:'approval',text:'private',requestId:'private'}
  ]})
  await new Promise(resolve=>setTimeout(resolve,1500))
  client.disconnect()
  await new Promise(resolve=>setTimeout(resolve,250))
  await client.connect()
  await wait()
  assert.deepEqual(await client.request('echo',{reconnect:true}),{reconnect:true})
  assert.equal(client.recent.threads[0].title,'模型')
  assert.equal(client.recent.pages[threadId].items[0].text,'已缓存')
  assert.equal(JSON.stringify(client.recent).includes('private'),false)
  assert.equal(client.recent.pages[threadId].turnId,undefined)
  await assert.rejects(()=>openRecent(key,'wrong',Buffer.alloc(50).toString('base64')))
  await client.unpair()
  assert.equal(key,null)
  assert.equal(client.recent,undefined)
  console.log('Mobile + relay + Swift passed, including file, reconnect and unpair')
}finally{ client.disconnect() }
