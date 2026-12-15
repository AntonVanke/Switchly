import assert from 'node:assert/strict'
import {actionRoute,beginSend,formatElapsed,packDraft,restoreSend,routeSend,taskChanged,unpackDraft,updateSend} from '../Remote/web/src/sendMode.ts'
import {continueList,numberLines} from '../Remote/web/src/lists.ts'

for(const [value,next] of [
  ['1. 首项','2. '],['009、首项','010、'],['8）任务','9）'],['1.没有空格','2.'],
  ['   4)  Child','   5)  '],['- 文稿','- '],['- [x] 已完成','- [ ] '],['• 图片','• ']
]){
  const text=value+'\n'+next
  assert.deepEqual(continueList(value,value.length),{text,caret:text.length})
}
for(const value of ['3.1415','2．50','-20','2026-12-13','普通文字','  ~~~\n2. code','~~~\n2. ']){
  assert.equal(continueList(value,value.length),undefined)
}
const exit='1. 结束\n2. '
assert.deepEqual(continueList(exit,exit.length),{text:'1. 结束\n',caret:6})
assert.deepEqual(continueList('1. abcdef',4,6),{text:'1. a\n2. def',caret:8})
assert.deepEqual(numberLines('',0),{text:'1. ',caret:3})
assert.deepEqual(numberLines('苹果\n牛奶\n水果',0,5),{text:'1. 苹果\n2. 牛奶\n水果',caret:11})
assert.deepEqual(numberLines('1. 苹果\n2. 牛奶',0,11),{text:'苹果\n牛奶',caret:5})
assert.equal(numberLines('2.75',0).text,'1. 2.75')
assert.equal(formatElapsed(62000),'01:02')
assert.equal(formatElapsed(3750200),'01:02:30')
assert.equal(formatElapsed(-900),'00:00')
assert.equal(routeSend('follow',true,true,true,false),'enqueue')
assert.equal(routeSend('steer',true,true,true,false),'steer')
assert.equal(routeSend('steer',true,true,false,false),'unavailable')
assert.equal(routeSend('follow',true,false,true,false),'unavailable')
assert.equal(routeSend('steer',false,true,false,false),'send')
assert.equal(routeSend('follow',false,true,false,true),'enqueue')
console.log('Composer numbering, selection, empty line, decimal, checklist and code fence checks passed')

const desktop={state:'thinking',followQueue:true,canSteer:true,canQueue:true,steerTurnId:'current',startedAt:420}
const cached={state:'thinking',startedAt:420,cachedAt:450}
assert.equal(actionRoute('steer',true,cached),'unavailable')
assert.equal(actionRoute('follow',true,cached),'unavailable')
assert.equal(actionRoute('steer',true,{...desktop,steerTurnId:undefined}),'unavailable')
assert.equal(actionRoute('steer',true,desktop),'steer')
assert.equal(actionRoute('follow',true,desktop),'enqueue')
for(const depth of ['persistent','xhigh',undefined]){
  const older={...desktop,depth,followQueue:undefined}
  assert.equal(actionRoute('follow',true,older),'unavailable','older Mac could steer queued follow-ups')
  assert.equal(actionRoute('steer',true,older),'steer')
}
assert.equal(actionRoute('follow',true,{...desktop,steerTurnId:undefined}),'unavailable')
assert.equal(actionRoute('steer',true,{...desktop,state:'reconnecting',modelBusy:true}),'unavailable')
assert.equal(actionRoute('steer',true,{turnId:'owned'}),'steer')
assert.equal(actionRoute('steer',false,{state:'idle',canQueue:true,queued:['pending']}),'unavailable')
assert.equal(taskChanged(cached,desktop),false)
assert.equal(taskChanged(cached,{...desktop,startedAt:460}),true)
assert.equal(taskChanged(desktop,{...desktop,steerTurnId:'different'}),true)
assert.equal(taskChanged(desktop,{state:'idle'}),true)
assert.equal(taskChanged(desktop,{turnId:'current'}),false)
assert.equal(actionRoute('steer',false,{state:'idle',modelBusy:true}),'send')
assert.equal(actionRoute('steer',false,{state:'idle',blockedReason:'quota'}),'unavailable')
console.log('Cached actions, live task identity, model capacity and queue routing passed')

const firstFile=new File(['before'],'附件.png',{type:'image/png'})
const secondFile=new File(['after'],'附件.png',{type:'image/png'})
const initialDraft={text:'1. 手机发送\n2. 桌面引导',files:[firstFile],tool:'app://demo',toolName:'示例',
  plan:true,model:'astra',depth:'high',fast:false,replies:{pending:{text:'回答草稿'}}}
const uploading=beginSend(initialDraft,'one','steer')
assert.equal(uploading.outgoing.state,'upload')
assert.equal(uploading.text,'')
assert.equal(uploading.files.length,0)
assert.equal(uploading.outgoing.files[0],firstFile)
assert.equal(uploading.replies,initialDraft.replies)
assert.equal(uploading.model,initialDraft.model)
const nextDraft={...uploading,text:'第二份草稿',files:[secondFile]}
const pendingSend=updateSend(nextDraft,'one',{state:'sending'})
assert.equal(updateSend(pendingSend,'different-id'),pendingSend)
const held=updateSend(pendingSend,'one',{state:'uncertain',issue:'正在核对'})
const packed=packDraft(held)
const {files,...header}=packed
assert.equal(files.length,2)
assert.equal('files' in header.outgoing,false)
const restored=unpackDraft({...JSON.parse(JSON.stringify(header)),files})
assert.equal(restored.outgoing.id,'one')
assert.equal(restored.outgoing.text,initialDraft.text)
assert.equal(restored.text,'第二份草稿')
assert.equal(restored.outgoing.files[0],firstFile)
assert.equal(restored.files[0],secondFile)
assert.deepEqual(unpackDraft(packDraft(initialDraft)),initialDraft)
const delivered=updateSend(restored,'one')
assert.equal(delivered.outgoing,undefined)
assert.equal(delivered.text,nextDraft.text)
assert.deepEqual(delivered.files,[secondFile])
assert.equal(delivered.tool,undefined)
assert.equal(delivered.plan,undefined)
assert.equal(delivered.replies.pending.text,'回答草稿')
const again=beginSend(delivered,'two','enqueue')
assert.equal(updateSend(again,'one',{state:'failed'}),again)
const recovered=restoreSend(restored)
assert.equal(recovered.text,initialDraft.text+'\n'+nextDraft.text)
assert.equal(recovered.tool,initialDraft.tool)
assert.equal(recovered.files[0],firstFile)
assert.equal(recovered.files[1],secondFile)
assert.equal(recovered.outgoing,undefined)
assert.equal(beginSend({text:'hello',files:[]},'three','send').outgoing.state,'sending')
const selected=beginSend(initialDraft,'pending','send')
assert.equal(updateSend(selected,'pending',{state:'failed'}).model,initialDraft.model)
assert.equal(updateSend(selected,'pending').model,undefined)
assert.equal(updateSend({...selected,depth:'low'},'pending').depth,'low')
assert.equal(delivered.model,initialDraft.model)
console.log('Pending sends, exact receipts, file separation, reconnect recovery and follow-up drafts passed')

import {resolveQuestions,answerFor,acknowledgedAnswer,sameAnswer,receivedQuestion} from '../Remote/web/src/questions.ts'
const call='call_test'
const qs=[{id:'0',question:'模型',options:[{label:'第 1 张'}]},{id:'1',question:'相册'}]
const card={id:call,kind:'question',questions:qs,requestId:'t/'+call}
const values=['第 1 张\n说明','第 2 张']
const payload=qs.map((q,i)=>({questionItemId:JSON.stringify(['request_user_input_async',call,i]),question:q.question,answer:values[i]}))
const reply={id:'u',kind:'user',text:'\n<send_user_message_question_reply>\n'+JSON.stringify(payload)+'\n</send_user_message_question_reply>\r\n'}
const separate=resolveQuestions([reply])
assert.equal(separate[0].replyTo,call)
const answerDraft={requestId:card.requestId,step:1,choices:{0:['第 1 张']},notes:{0:'说明',1:'第 2 张'}}
const confirmedCard={threadId:'t',requestId:card.requestId}
const savedAnswers={[call]:{...answerDraft,clientAnswerId:'ticket'}}
assert.deepEqual(receivedQuestion([card],savedAnswers,card.requestId).answers,{0:values[0],1:values[1]})
assert.equal(receivedQuestion([card],savedAnswers,'other'),undefined)
assert.equal(receivedQuestion([card],{[call]:answerDraft},card.requestId),undefined)
assert.equal(receivedQuestion([{...card,answered:'Mac'}],savedAnswers,card.requestId),undefined)
assert.equal(sameAnswer(confirmedCard,'t',card.requestId),true)
for(const changes of [{threadId:'other'},{requestId:'other'},{pending:true},{unknown:true},{failed:'过期'}]){
  assert.equal(sameAnswer({...confirmedCard,...changes},'t',card.requestId),false)
}
assert.equal(acknowledgedAnswer([card],call,answerDraft,card.requestId),false)
assert.equal(acknowledgedAnswer([{...separate[0],answers:{0:'第 1 张\r\n说明\n',1:'第 2 张'}}],call,answerDraft,''),true)
assert.equal(acknowledgedAnswer(separate,call,answerDraft,''),true)
assert.equal(acknowledgedAnswer(separate,'older',answerDraft,''),false)
assert.equal(acknowledgedAnswer(separate,call,{...answerDraft,notes:{0:'另一条草稿'}},''),false)
assert.equal(acknowledgedAnswer([{...separate[0],answers:{0:values[0]}}],call,answerDraft,''),false)
assert.equal(acknowledgedAnswer([],call,answerDraft,card.requestId),true)
assert.equal(acknowledgedAnswer([],call,{...answerDraft,requestId:''},''),false)
for(const history of [[card,reply],[card,...separate],[reply,card]]){
  const parsed=resolveQuestions(history)
  assert.equal(acknowledgedAnswer(parsed,call,answerDraft,''),true)
  assert.equal(parsed.length,1)
  assert.equal(parsed[0].requestId,undefined)
  assert.deepEqual(answerFor(parsed[0],0),{selected:'第 1 张',note:'说明'})
  assert.equal(answerFor(parsed[0],1).note,'第 2 张')
}
assert.equal(resolveQuestions([{...reply,text:'示例'+reply.text}])[0].kind,'user')
console.log('Question replies across legacy, live and paginated history passed')

const {joinImage}=await import('../Remote/web/src/imageTransfer.ts')
const first={mime:'image/png',offset:0,total:5,transfer:'a',part:'AAEC'}
const last={...first,offset:3,part:'AwQ='}
assert.equal(await joinImage(first,async (id,offset)=>id==='a'&&offset===3?last:undefined),'data:image/png;base64,AAECAwQ=')
for(const bad of [{...last,offset:1},{...last,transfer:'b'},{...last,part:''},{...last,mime:'image/svg+xml'},{...last,total:4}]){
  await assert.rejects(()=>joinImage(first,async()=>bad))
}
console.log('Original image reconstruction and mixed or incomplete parts passed')

const {joinHistory,insertHistory,joinIndex,settleHistory}=await import('../Remote/web/src/history.ts')
const page=(ids,cursor)=>({items:ids.map(id=>({id:String(id),kind:'assistant',text:'m'+id})),state:'idle',cursor})
const ids=p=>p.items.map(row=>+row.id)
const oldPage=page([1,2,3,4])
const newPage=page([8,9,10],'after7')
const kept=joinHistory(oldPage,newPage)
assert.deepEqual(ids(kept),[1,2,3,4,8,9,10])
assert.equal(kept.gaps[0].before,'8')
assert.equal(kept.gaps[0].cursor,'after7')
const updated=joinHistory(kept,page([9,10,11],'after8'))
assert.deepEqual(ids(updated),[1,2,3,4,8,9,10,11])
assert.equal(updated.gaps.length,1)
const middle=insertHistory(updated,page([5,6,7],'after4'),'after7')
assert.deepEqual(ids(middle),[1,2,3,4,5,6,7,8,9,10,11])
const closed=insertHistory(middle,page([1,2,3,4]),'after4')
assert.deepEqual(ids(closed),[1,2,3,4,5,6,7,8,9,10,11])
assert.ok(!closed.gaps?.length&&!closed.cursor)
assert.deepEqual(ids(joinHistory(closed,page([]))),ids(closed))
const clipped=joinHistory(closed,page([10,11,12]),true)
assert.deepEqual(ids(clipped),[1,2,3,4,5,6,7,8,9,10,11,12])
assert.deepEqual(ids(joinHistory(closed,page([2,3]))),[2,3])
const fallback=joinHistory(closed,{...page([10,11,12]),partial:true})
assert.deepEqual(ids(fallback),ids(clipped))
const trimmed=joinHistory({items:[{id:'1',kind:'question',requestId:'stale',streaming:true,text:'a'},
  {id:'2',kind:'assistant',text:'123456789',detail:'abcdef'}],state:'running'},
  {items:[{id:'2',kind:'assistant',text:'123…',detail:'abc…'}],state:'idle'},true)
assert.equal(trimmed.items[1].text,'123456789')
assert.equal(trimmed.items[1].detail,'abcdef')
assert.equal(trimmed.items[0].requestId,undefined)
assert.equal(trimmed.items[0].streaming,undefined)
const page1=joinHistory(page([2,3],'first'),page([3,4],'second'))
assert.equal(page1.cursor,'first')
assert.deepEqual(ids(insertHistory(page1,page([1]),'first')),[1,2,3,4])
assert.deepEqual(joinIndex([{id:'one',title:'old',updatedAt:1},{id:'two',updatedAt:4}],[{id:'one',title:'new',updatedAt:7}]).map(t=>t.title||t.id),['new','two'])
console.log('Saved threads, partial history, gaps, pagination and empty replies passed')
const waiting={state:'waiting',turnId:'turn',canSteer:true,steerTurnId:'turn',items:[card,{id:'a',kind:'approval',decisions:['accept'],requestId:'prompt'}]}
assert.deepEqual(settleHistory(waiting),waiting)
for(const state of ['idle','paused','failed','waiting']){
  const result=settleHistory({...waiting,state,durationMs:145556})
  assert.equal(result.state,state==='waiting'?'idle':state)
  assert.equal(result.durationMs,145556)
  assert.equal(result.turnId,undefined)
  assert.ok(!result.canSteer)
  assert.deepEqual(result.items[0].questions,qs)
  assert.ok(result.items.every(i=>!i.requestId&&!i.decisions))
}
assert.equal(settleHistory({...waiting,state:'idle'}).items[0].requestId,undefined)
assert.equal(joinIndex([],[{id:'thread',state:'waiting',durationMs:145556}])[0].state,'idle')
assert.equal(joinIndex([],[{id:'thread',state:'waiting',startedAt:100}])[0].state,'waiting')
console.log('Terminal and cached question states, frozen elapsed time and stale action cleanup passed')
const {formatAnswerDraft}=await import('../Remote/web/src/questions.ts')
const local={choices:{0:['手机'],1:['左侧']},notes:{1:'附注',2:'你好\n中文 123 🐳'},step:2,requestId:'t/q'}
assert.equal(formatAnswerDraft([{id:'0'},{id:'1'},{id:'2'}],local),'1. 手机\n2. 左侧\n附注\n3. 你好\n中文 123 🐳')
assert.equal(formatAnswerDraft([{id:'2'}],local),'你好\n中文 123 🐳')
assert.equal(formatAnswerDraft([{id:'0'},{id:'1'},{id:'2'}],{...local,choices:{}}),'2. 附注\n3. 你好\n中文 123 🐳')
assert.equal(formatAnswerDraft([{id:'unanswered'}],local),'')

const priorProject={id:'chat',title:'project change',updatedAt:1,state:'idle',project:'A',cwd:'/A',projectId:'first'}
const [unassigned]=joinIndex([priorProject],[{id:'chat',title:'project change',updatedAt:2,state:'idle',project:''}])
assert.equal(unassigned.cwd,undefined,'a chat removed from a project must not create its next chat there')
const [moved]=joinIndex([priorProject],[{id:'chat',title:'project change',updatedAt:2,state:'idle',project:'B',projectId:'second'}])
assert.equal(moved.cwd,undefined)
