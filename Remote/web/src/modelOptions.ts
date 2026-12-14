import type {Draft, History, Options} from './data'

type Model=Options['models'][number]
type Selection=Pick<Draft,'model'|'depth'|'fast'>

export function modelDepths(model:Model){
  return model.depths.filter(d=>d!=='disabled')
}

export function composerModel(draft:Draft,history:History|undefined,models:Model[],active:boolean):Selection{
  const current=active||!draft.model?history:draft
  const model=current?.model
  const selected=models.find(m=>m.id===model)
  let depth=current?.depth
  if(active)return {model,depth:depth==='disabled'?'none':depth,fast:current?.fast}
  const available=selected&&modelDepths(selected)
  if(depth==='disabled'){
    depth=available?.includes('none')?'none':undefined
  }else if(available&&depth&&!available.includes(depth)&&!['persistent','ultra'].includes(depth)){
    depth=undefined
  }
  return {model,depth,fast:selected&&!selected.fast?undefined:current?.fast}
}
