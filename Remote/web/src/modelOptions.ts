import type {Draft, History, Options} from './data'

type Model=Options['models'][number]
type Selection=Pick<Draft,'model'|'depth'|'fast'>
const astra='gpt-6.3-astra'
const efforts=['max','xhigh','high','medium','low','none']

export function modelDepths(model:Model){
  return model.depths.filter(d=>d!=='disabled'&&(model.id!==astra||efforts.includes(d)))
}

export function composerModel(draft:Draft,history:History|undefined,models:Model[],active:boolean):Selection{
  const current=active||!draft.model?history:draft
  const model=current?.model
  const selected=models.find(m=>m.id===model)
  let depth=current?.depth
  if(active)return {model,depth:depth==='disabled'?'none':depth,fast:current?.fast}
  const available=selected?modelDepths(selected):model===astra?efforts:[]
  if(model===astra&&(depth==='persistent'||depth==='ultra')){
    depth=efforts.find(d=>available.includes(d))
  }else if(depth==='disabled'){
    depth=available.includes('none')?'none':undefined
  }else if(selected&&depth&&!available.includes(depth)){
    depth=undefined
  }
  return {model,depth,fast:selected&&!selected.fast?undefined:current?.fast}
}
