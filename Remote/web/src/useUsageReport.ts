import {useEffect,useRef,useState} from 'react'
import {client} from './transport'
import {errorText} from './ui'

// Refresh only the open view. An unchanged revision leaves the entire chart tree alone.
export function useUsageReport<T extends {revision?:string,loading?:boolean}>(
  method:'usage'|'sessionUsage',online:boolean,merge?:(previous:T,next:T)=>T
){
  const [value,setValue]=useState<T>()
  const [error,setError]=useState('')
  const [busy,setBusy]=useState(false)
  const [attempt,retry]=useState(0)
  const latest=useRef<T>(undefined)
  useEffect(()=>{
    if(!online){setBusy(false);return}
    let disposed=false,reading=false,timer:number
    const update=async()=>{
      clearTimeout(timer)
      if(disposed||reading||document.hidden)return
      reading=true
      let delay=method==='usage'?3000:2000
      try{
        const previous=latest.current
        const reply:T|{unchanged:true}=await client.request(method,{
          revision:previous?.revision,incremental:merge&&!!previous
        })
        if(disposed)return
        if(!('unchanged' in reply)){
          latest.current=previous&&merge?merge(previous,reply):reply
          setValue(latest.current)
          if(!reply.revision&&!reply.loading)delay=60000
        }
        setError('')
      }catch(e){
        if(!disposed)setError(errorText(e))
        delay=15000
      }finally{
        reading=false
        if(!disposed){
          setBusy(false)
          if(!document.hidden)timer=window.setTimeout(update,delay)
        }
      }
    }
    if(!latest.current)setBusy(true)
    void update()
    document.addEventListener('visibilitychange',update)
    return ()=>{disposed=true;clearTimeout(timer);document.removeEventListener('visibilitychange',update)}
  },[method,online,attempt,merge])
  const run=()=>{setBusy(true);setError('');retry(n=>n+1)}
  return {value,error,busy,run}
}
