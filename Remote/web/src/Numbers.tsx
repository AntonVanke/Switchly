import {memo,useState} from 'react'
import {reducedMotion} from './motion'
import {changedDigits,tokenCount} from './usageNumbers'

export const Digits=memo(function Digits({value,title}:{value:string|number,title?:string}){
  const label=String(value)
  const [part,setPart]=useState({label,start:0,end:0})
  if(label!==part.label){
    setPart(document.hidden||reducedMotion.matches?{label,start:0,end:0}:changedDigits(part.label,label))
  }
  const {start,end}=part
  return <span className="digits" title={title}>{start===end?label:<>
    {label.slice(0,start)}<span key={label} className="speedDigit">{label.slice(start,end)}</span>{label.slice(end)}
  </>}</span>
})

export function Tokens({n,precise=false}:{n?:number,precise?:boolean}){
  return <Digits value={tokenCount(n,precise)} title={n===undefined?undefined:tokenCount(n,true)+' Token'}/>
}
