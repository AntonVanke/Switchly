import assert from 'node:assert/strict'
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
console.log('Composer numbering, selection, empty line, decimal, checklist and code fence checks passed')
