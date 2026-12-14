import assert from 'node:assert/strict'
import {tokenCount,changedDigits} from '../Remote/web/src/usageNumbers.ts'
import {mergeReport,summarize} from '../Remote/web/src/sessionReport.ts'

for(const [n,expected] of [
  [undefined,'-'],[0,'0'],[9999,'9,999'],[10_000,'1 万'],[10_050,'1.01 万'],
  [1_475_222,'147.52 万'],[83_638_612,'8,363.86 万'],[99_999_949,'9,999.99 万'],
  [99_999_950,'1 亿'],[1_569_685_951,'15.7 亿'],[999_999_999_999,'1 万亿']
])assert.equal(tokenCount(n),expected)
assert.equal(tokenCount(83_638_612,true),'83,638,612')

for(const [from,to,change] of [
  ['79%','78%','8'],['100%','99%','99'],['10%','0%','0'],['77%','77%',''],
  ['8,363.86 万','8,365.63 万','5.63'],['还有 17 天','还有 16 天','6'],
  ['12/19 12:01','12/19 12:02','2'],['-','0%','0%']
]){
  const {start,end}=changedDigits(from,to)
  assert.equal(to.slice(start,end),change)
}

const turn=(day,tokens)=>({day,tokens,id:'t',timestamp:Date.parse(day),title:'T',input:tokens-1,output:1})
const row=(id,tokens)=>({id,title:id,project:id,turns:[turn('2026-12-14',tokens)]})
const initial={revision:'a',today:'2026-12-14',partial:false,sessions:[row('a',10),row('b',20),row('c',30)]}
const updated={...row('a',80),turns:[turn('2026-12-14',80),turn('2026-12-13',12),turn('2026-12-07',18)]}
const delta={...initial,revision:'b',sessions:[updated,row('d',8)],removed:['b']}
const merged=mergeReport(initial,delta)
assert.deepEqual(merged.sessions.map(s=>s.id),['a','c','d'])
assert.equal(merged.sessions[1],initial.sessions[2])
assert.equal(merged.revision,'b')
assert.equal(summarize(merged,7,'',false).total,130)
const week=summarize(merged,7,'a',false)
assert.equal(week.count,1)
assert.equal(week.entries[0].turns[0].input,90)
assert.equal(week.entries[0].turns[0].cached,undefined)
assert.deepEqual(week.bars.map(bar=>bar.tokens),[0,0,0,0,0,12,80])
for(const days of [30,90])assert.equal(summarize(merged,days,'a',false).total,110)
assert.equal(mergeReport(merged,initial),initial)
assert.equal(mergeReport(initial,{...delta,sessions:[],removed:[]}).sessions.length,3)
console.log('Usage units, digit transitions, partial updates, full snapshots and date ranges passed')
