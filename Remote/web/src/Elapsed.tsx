import {useEffect,useState} from 'react'
import {formatElapsed} from './sendMode'
import type {TaskTime} from './data'

export function Elapsed({task,ticking}:{task?:TaskTime,ticking:boolean}){
  const start=task?.startedAt
  const live=ticking&&task?.durationMs==null
  const [now,setNow]=useState(Date.now)
  useEffect(()=>{
    if(!start||!live)return
    const tick=()=>setNow(Date.now())
    tick()
    const timer=setInterval(tick,1000)
    document.addEventListener('visibilitychange',tick)
    return ()=>{clearInterval(timer);document.removeEventListener('visibilitychange',tick)}
  },[start,live])
  const ms=live&&start?now-start*1000:task?.durationMs
  if(ms==null||!Number.isFinite(ms))return null
  return <time className="elapsed" role="timer" aria-live="off" aria-label={'任务耗时 '+formatElapsed(ms)}>{formatElapsed(ms)}</time>
}
