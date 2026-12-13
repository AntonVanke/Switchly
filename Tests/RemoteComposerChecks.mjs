import assert from 'node:assert/strict'
import {formatElapsed,routeSend} from '../Remote/web/src/sendMode.ts'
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
assert.equal(routeSend('steer',false,true,false,false),'send')
assert.equal(routeSend('follow',false,true,false,true),'enqueue')
console.log('Composer numbering, selection, empty line, decimal, checklist and code fence checks passed')

import {resolveQuestions,answerFor} from '../Remote/web/src/questions.ts'
const call='call_test'
const qs=[{id:'0',question:'模型',options:[{label:'第 1 张'}]},{id:'1',question:'相册'}]
const card={id:call,kind:'question',questions:qs,requestId:'t/'+call}
const values=['第 1 张\n说明','第 2 张']
const payload=qs.map((q,i)=>({questionItemId:JSON.stringify(['request_user_input_async',call,i]),question:q.question,answer:values[i]}))
const reply={id:'u',kind:'user',text:'\n<send_user_message_question_reply>\n'+JSON.stringify(payload)+'\n</send_user_message_question_reply>\r\n'}
const separate=resolveQuestions([reply])
assert.equal(separate[0].replyTo,call)
for(const history of [[card,reply],[card,...separate],[reply,card]]){
  const parsed=resolveQuestions(history)
  assert.equal(parsed.length,1)
  assert.equal(parsed[0].requestId,undefined)
  assert.deepEqual(answerFor(parsed[0],0),{selected:'第 1 张',note:'说明'})
  assert.equal(answerFor(parsed[0],1).note,'第 2 张')
}
assert.equal(resolveQuestions([{...reply,text:'示例'+reply.text}])[0].kind,'user')
console.log('Question replies across legacy, live and paginated history passed')
