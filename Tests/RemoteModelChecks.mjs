import assert from 'node:assert/strict'
import {composerModel,modelDepths} from '../Remote/web/src/modelOptions.ts'

const model='gpt-6.3-astra'
const depths=['low','medium','high','xhigh','max']
const current={id:model,depths:[...depths,'ultra','persistent','disabled'],fast:true}
const limited={...current,depths:['none','low','xhigh','persistent']}
const standard={...current,depths}
const history={model,depth:'persistent',fast:true}
const draft={model,depth:'ultra',fast:false}
assert.deepEqual(modelDepths(current),[...depths,'ultra','persistent'])
assert.deepEqual(modelDepths(standard),depths)
for(const entry of [current,standard,limited]){
  assert.deepEqual(composerModel(draft,history,[entry],true),history)
}
for(const catalog of [[current],[limited],[]]){
  assert.deepEqual(composerModel({},history,catalog,false),history)
  const saved={...draft,depth:'persistent'}
  assert.deepEqual(composerModel(saved,{...history,depth:'max'},catalog,false),saved)
}
for(const depth of [...depths,'persistent','ultra']){
  assert.deepEqual(composerModel({...draft,depth},history,[current],false),{...draft,depth})
}
assert.equal(composerModel({},history,[standard],false).depth,'persistent')
assert.equal(composerModel(draft,history,[limited],false).depth,'ultra')
assert.equal(composerModel({...draft,depth:'disabled'},history,[current],false).depth,undefined)
assert.equal(composerModel({...draft,depth:'disabled'},history,[limited],false).depth,'none')
assert.equal(composerModel({...draft,model:'other'},history,[{...current,id:'other'}],false).depth,'ultra')
assert.equal(history.depth,'persistent')
assert.equal(draft.depth,'ultra')
console.log('Persistent, Ultra, saved drafts and active desktop settings passed')
