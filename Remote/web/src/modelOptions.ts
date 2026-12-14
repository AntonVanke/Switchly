import type {DesktopSelection, Draft, History, Options} from './data'

type Model=Options['models'][number]
export type Selection=Pick<Draft,'model'|'depth'|'fast'>

export function modelDepths(model:Model){
  return model.depths.filter(d=>d!=='disabled')
}

export function composerModel(draft:Draft,history:History|undefined,models:Model[],active:boolean,desktop?:DesktopSelection):Selection{
  const current=active?history:draft.model?draft:desktop??history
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

export function confirmedSelection(choice:Selection,reply:{selection?:DesktopSelection,deferred?:boolean}){
  if(reply.deferred===true)return
  const actual=reply.selection
  if(!actual||actual.source!=='composer'||actual.model!==choice.model||
    choice.depth&&choice.depth!==actual.depth||choice.fast!=null&&choice.fast!==actual.fast){
    throw new Error('未能核实 Mac 的模型设置，请重新查看')
  }
  return actual
}
