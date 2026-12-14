import {useState} from 'react'
import './chooser.css'
import {Box,Check,ChevronDown,ChevronRight,Layers,Sparkle,Zap} from 'lucide-react'
import {normalizeDepth} from './Activity'
import type {Draft,Options} from './data'
import {modelDepths} from './modelOptions'
export {composerModel} from './modelOptions'

type Model=Options['models'][number]
export const modelLabel=(name:string)=>name.replace(/^(GPT-\d+(?:\.\d+)?)-/i,'$1 ')

type Props={
  models:Model[],chosen?:Model,depth?:string,fast?:boolean,disabled:boolean,
  update:(values:Partial<Draft>)=>void
}

const mainLevels=['low','medium','high','xhigh','max','persistent']

export function ModelChooser({models,chosen,depth,fast,disabled,update}:Props){
  const [all,setAll]=useState(false)
  const [moreDepth,setMoreDepth]=useState<boolean>()
  const [first,setFirst]=useState(chosen?.id)
  const [speed,setSpeed]=useState<boolean>()
  const sorted=[...models].sort((a,b)=>Number(b.id===first)-Number(a.id===first))
  const preferred=sorted.filter((m,i)=>i===0||!/astra|sol|terra/i.test(m.name)||
    !sorted.slice(0,i).some(other=>other.name.split(/[- ]/).at(-1)===m.name.split(/[- ]/).at(-1)))
  const featured=[...preferred,...sorted.filter(m=>!preferred.includes(m))].slice(0,3)
  const rows=all?[...featured,...sorted.filter(m=>!featured.includes(m))]:featured
  const levels=chosen?modelDepths(chosen):[]
  if(disabled&&depth&&!levels.includes(depth))levels.push(depth)
  const primary=mainLevels.filter(d=>levels.includes(d))
  const visible=primary.length>=3?primary:[...levels].filter(d=>d!=='auto').slice(0,5)
  const extras=['auto',...levels.filter(d=>d!=='auto'&&!visible.includes(d))]
  const showExtras=visible.length===0||(moreDepth??(!!depth&&!visible.includes(depth)&&depth!=='auto'))
  const select=(next:Model)=>{
    setSpeed(undefined)
    update({model:next.id,depth:modelDepths(next).includes(depth||'')?depth:undefined,fast:undefined})
    setMoreDepth(undefined)
  }
  const depths=(list:string[])=><div className="levelStrip" role="group" aria-label="思考深度"
    style={list.length===6?{gridTemplateColumns:'repeat(6,minmax(0,1fr))'}:undefined}>
    {list.map(d=><button key={d} type="button" aria-pressed={(depth||'auto')===d} disabled={disabled}
      onClick={()=>update({model:chosen?.id,depth:d==='auto'?undefined:d,fast:speed})}>{normalizeDepth(d)}</button>)}
  </div>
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
      <h4 className="spread">思考深度
        {!!visible.length&&<button type="button" className="levelMore" aria-expanded={showExtras}
          onClick={()=>setMoreDepth(!showExtras)}>{showExtras?'收起':depth&&depth!=='auto'?(visible.includes(depth)?'更多':normalizeDepth(depth)):'自动'}<ChevronDown/></button>}
      </h4>
      {!!visible.length&&depths(visible)}
      {showExtras&&depths(extras)}
    </>}
    {chosen?.fast&&<button type="button" className="fastMode" role="switch" aria-checked={!!fast} disabled={disabled}
      onClick={()=>{setSpeed(!fast);update({model:chosen.id,fast:!fast,depth})}}><Zap/>快速模式<span className="speedToggle"/></button>}
  </div>
}
