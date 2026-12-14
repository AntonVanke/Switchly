import assert from 'node:assert/strict'
import {confirmationTime,confirmedReceipt,packDraft,unpackDraft} from '../Remote/web/src/sendMode.ts'

// Metadata only. No transport, desktop controls, draft content or submission.
const threadId='thread-a'
const id='1b670016-4e6a-4dcf-9e66-811eafc59401'
const draft={id,state:'sending',route:'send'}
const event={event:'thread',threadId,confirmedClientMessageId:id}
const match=(change={},update={},target=threadId)=>confirmedReceipt(target,{...draft,...change},{...event,...update})
assert.deepEqual(match(),{threadId})
assert.deepEqual(match({state:'uncertain',route:'steer'}),{threadId})
assert.deepEqual(match({route:'enqueue'},{confirmedQueueToken:'pending-a'}),{threadId,queued:'pending-a'})
assert.deepEqual(match({route:'enqueue'}),{threadId})
assert.equal(match({}, {}, ''),undefined)
for(const unsupported of [{relinked:true},{state:'upload'},{state:'failed'},{id:'different'}]){
  assert.equal(match(unsupported),undefined)
}
for(const mismatch of [{event:'recent'},{threadId:'thread-b'},{confirmedClientMessageId:undefined},
  {confirmedClientMessageId:'another'},{confirmedQueueToken:'pending-a'}]){
  assert.equal(match({},mismatch),undefined)
}
for(const invalid of [null,'',true])assert.equal(match({route:'enqueue'},{confirmedQueueToken:invalid}),undefined)
const checking={...draft,state:'uncertain',checkingSince:10000,files:[]}
assert.equal(confirmationTime(checking,10000),5000)
assert.equal(confirmationTime(checking,14250),750)
assert.equal(confirmationTime(checking,15000),0)
const afterRestart=unpackDraft(packDraft({text:'',files:[],outgoing:checking}))
assert.equal(confirmationTime(afterRestart.outgoing,16500),0)
for(const patch of [{checkingSince:undefined},{relinked:true},{state:'failed'},{issue:'内容仍在 Mac 输入框'}]){
  assert.equal(confirmationTime({...checking,...patch},11000),0)
}
console.log('Receipt metadata checks passed')

import {keepPhotos,recentPhotos} from '../Remote/web/src/recentPhotos.ts'
const device={},photo={type:'image/jpeg',size:1024}
const item={kind:'user',clientMessageId:id,attachments:[{resource:'first'},{resource:'second'}]}
let expire
globalThis.window={setTimeout(fn){expire=fn;return 1}}
try{
  const photos=[photo,photo]
  keepPhotos(device,threadId,id,photos)
  assert.equal(recentPhotos(device,threadId,item),photos)
  assert.equal(recentPhotos({},threadId,item),undefined)
  assert.equal(recentPhotos(device,'another',item),undefined)
  assert.equal(recentPhotos(device,threadId,{...item,clientMessageId:'other'}),undefined)
  assert.equal(recentPhotos(device,threadId,{...item,attachments:item.attachments.slice(1)}),undefined)
  expire()
  assert.equal(recentPhotos(device,threadId,item),undefined)
}finally{delete globalThis.window}
console.log('Local photo association and expiry checks passed')
