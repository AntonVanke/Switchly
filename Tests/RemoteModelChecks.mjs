import assert from 'node:assert/strict'
import {composerModel,modelDepths,confirmedSelection,preselectModel,canApplyModel} from '../Remote/web/src/modelOptions.ts'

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

const desktop={model,depth:'medium',fast:false,source:'composer'}
assert.equal(composerModel({},history,[current],false,desktop).depth,'medium')
assert.equal(composerModel({},undefined,[current],false,desktop).depth,'medium')
assert.equal(composerModel({},history,[current],true,desktop).depth,'persistent')
assert.equal(composerModel(draft,history,[current],false,desktop).depth,'ultra')
assert.equal(composerModel({},undefined,[current],false).model,undefined)
assert.deepEqual(confirmedSelection({model,depth:'medium'},{selection:desktop}),desktop)
assert.equal(confirmedSelection(draft,{deferred:true}),undefined)
for(const selection of [undefined,desktop,{...draft,source:'recent'},{...draft,source:'composer',fast:true},
  {...draft,model:'other',source:'composer'}]){
  assert.throws(()=>confirmedSelection(draft,{selection}),/核实/)
}
console.log('Live composer, current turn, pending choice and verified Mac confirmations passed')

const available={modelSwitch:true,models:[current]}
const preset=preselectModel(draft,{model,depth:'persistent'})
assert.deepEqual(preset,{model,depth:'persistent',fast:false})
assert.deepEqual(preselectModel(preset,{model:'other'}),{model:'other',depth:undefined,fast:undefined})
assert.ok(canApplyModel(available,desktop,false,preset))
for(const [config,ref,active,choice] of [
  [available,undefined,false,preset],
  [available,{...desktop,source:'recent'},false,preset],
  [available,{...desktop,source:'desktop'},false,preset],
  [available,desktop,true,preset],
  [available,desktop,false,desktop],
  [{...available,modelSwitch:false},desktop,false,preset],
  [{...available,models:[standard]},desktop,false,preset],
  [available,desktop,false,{...preset,depth:'disabled'}]
])assert.equal(canApplyModel(config,ref,active,choice),false)
console.log('Phone presets and desktop selection scope passed')
