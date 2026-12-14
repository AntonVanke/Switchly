import {useState} from 'react'
import './chooser.css'
import {Box,Check,ChevronDown,ChevronRight,Layers,Sparkle,Zap} from 'lucide-react'
import {normalizeDepth} from './Activity'
import type {Options} from './data'
import {modelDepths,type Selection} from './modelOptions'
export {composerModel} from './modelOptions'

type Model=Options['models'][number]
export const modelLabel=(name:string)=>name.replace(/^(GPT-\d+(?:\.\d+)?)-/i,'$1 ')

type Props={
  models:Model[],chosen?:Model,depth?:string,fast?:boolean,disabled:boolean,
  update:(values:Selection)=>void
}

export function ModelChooser({models,chosen,depth,fast,disabled,update}:Props){
  const [all,setAll]=useState(false)
  const [first,setFirst]=useState(chosen?.id)
  const sorted=[...models].sort((a,b)=>Number(b.id===first)-Number(a.id===first))
  const preferred=sorted.filter((m,i)=>i===0||!/astra|sol|terra/i.test(m.name)||
    !sorted.slice(0,i).some(other=>other.name.split(/[- ]/).at(-1)===m.name.split(/[- ]/).at(-1)))
  const featured=[...preferred,...sorted.filter(m=>!preferred.includes(m))].slice(0,3)
  const rows=all?[...featured,...sorted.filter(m=>!featured.includes(m))]:featured
  const levels=chosen?modelDepths(chosen):[]
  const split=levels.length>5?Math.ceil(levels.length/2):levels.length
  const groups=levels.length>5?[levels.slice(0,split),levels.slice(split)]:[levels]
  const select=(next:Model)=>{
    if(next.id===chosen?.id)return
    update({model:next.id,depth:modelDepths(next).includes(depth||'')?depth:undefined,fast:undefined})
  }
  return <div className="modelSettings">
    <h4>模型</h4>
    <div className="modelRows">
      {rows.map(m=>{
        const Icon=/astra/i.test(m.name)?Sparkle:/terra/i.test(m.name)?Layers:Box
        return <button type="button" className="modelOption" key={m.id} disabled={disabled} aria-pressed={chosen?.id===m.id}
          onClick={()=>select(m)}><Icon/><span className="txt grow">{modelLabel(m.name)}</span>
          <span className="pickTick">{chosen?.id===m.id&&<Check/>}</span>
        </button>
      })}
      {models.length>3&&<button type="button" className="moreModels" aria-expanded={all}
        onClick={()=>{if(all&&chosen&&!featured.includes(chosen))setFirst(chosen.id);setAll(!all)}}>{all?'收起': '更多模型'}{all?<ChevronDown/>:<ChevronRight/>}</button>}
    </div>
    {chosen&&levels.length>0&&<>
      <h4>思考深度</h4>
      <div role="group" aria-label="思考深度">
        {groups.map(list=><div key={list[0]} className="levelStrip">
          {list.map(d=><button key={d} type="button" aria-pressed={depth===d} disabled={disabled}
            onClick={()=>update({model:chosen.id,depth:d,fast:undefined})}>{normalizeDepth(d)}</button>)}
        </div>)}
      </div>
    </>}
    {chosen?.fast&&<button type="button" className="fastMode" role="switch" aria-checked={!!fast} disabled={disabled}
      onClick={()=>update({model:chosen.id,fast:!fast,depth})}><Zap/>快速模式<span className="speedToggle"/></button>}
  </div>
}
