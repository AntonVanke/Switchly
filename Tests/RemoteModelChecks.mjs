import assert from 'node:assert/strict'
import {composerModel,modelDepths} from '../Remote/web/src/modelOptions.ts'

const model='gpt-6.3-astra'
const depths=['low','medium','high','xhigh','max']
const old={id:model,depths:[...depths,'persistent','ultra','disabled'],fast:true}
const current={...old,depths}
const history={model,depth:'persistent',fast:true}
const draft={model,depth:'ultra',fast:false}
for(const entry of [old,current]){
  assert.deepEqual(modelDepths(entry),depths)
  assert.deepEqual(composerModel(draft,history,[entry],true),history)
  assert.deepEqual(composerModel({},history,[entry],false),{...history,depth:'max'})
  assert.deepEqual(composerModel(draft,history,[entry],false),{...draft,depth:'max'})
  assert.equal(composerModel({...draft,depth:'disabled'},history,[entry],false).depth,undefined)
  assert.equal(composerModel({...draft,depth:'high'},history,[entry],false).depth,'high')
}
const limited={...old,depths:['none','low','xhigh','persistent']}
assert.equal(composerModel(draft,history,[limited],false).depth,'xhigh')
assert.equal(composerModel({...draft,depth:'disabled'},history,[limited],false).depth,'none')
assert.equal(composerModel({...draft,model:'other'},history,[{...old,id:'other'}],false).depth,'ultra')
assert.equal(history.depth,'persistent')
assert.equal(draft.depth,'ultra')
console.log('Mobile model choices, archived drafts and active desktop settings passed')
