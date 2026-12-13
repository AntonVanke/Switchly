import {useEffect,useState} from 'react'
import {formatElapsed} from './sendMode'
import type {TaskTime} from './data'

export function Elapsed({task,ticking}:{task?:TaskTime,ticking:boolean}){
  const start=task?.startedAt
  const [now,setNow]=useState(Date.now)
  useEffect(()=>{
    if(!start||!ticking)return
    const tick=()=>setNow(Date.now())
    tick()
    const timer=setInterval(tick,1000)
    document.addEventListener('visibilitychange',tick)
    return ()=>{clearInterval(timer);document.removeEventListener('visibilitychange',tick)}
  },[start,ticking])
  const ms=ticking&&start?now-start*1000:task?.durationMs
  if(ms==null||!Number.isFinite(ms))return null
  return <time className="elapsed" role="timer" aria-live="off" aria-label={'任务耗时 '+formatElapsed(ms)}>{formatElapsed(ms)}</time>
}
