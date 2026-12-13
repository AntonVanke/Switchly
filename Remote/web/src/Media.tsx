import {createContext,useContext,useEffect,useMemo,useRef,useState,type ReactNode} from 'react'
import {ChevronRight,FileText,ImageOff,PanelsTopLeft,RefreshCw} from 'lucide-react'
import {client} from './transport'
import type {Attachment} from './data'
import {errorText,Problem,Sheet} from './ui'

type Resource={src?:string,text?:string,html?:string}
function resources(threadId:string){
  const tasks=new Map<string,Promise<Resource>>()
  const queue:(()=>void)[]=[]
  let active=0,disposed=false
  function advance(){
    if(active<3)queue.shift()?.()
  }
  function read(key:string,full=false){
    const id=key+(full?':full':'')
    const hit=tasks.get(id)
    if(hit)return hit
    const task=new Promise<Resource>((resolve,reject)=>{
      const run=()=>{
        active++
        client.request('resource',{threadId,key,full}).then(value=>{
          if(!value?.src&&!value?.text&&!value?.html)throw Error('内容已不可用')
          if(!value.src||full)tasks.delete(id)
          resolve(value)
        }).catch(e=>{tasks.delete(id);reject(e)}).finally(()=>{active--;advance()})
      }
      if(disposed){reject(Error('对话已关闭'));return}
      if(full)queue.unshift(run)
      else queue.push(run)
      advance()
    })
    if(tasks.size>=96)tasks.delete(tasks.keys().next().value!)
    tasks.set(id,task)
    return task
  }
  return {read,close(){disposed=true;queue.splice(0);tasks.clear()}}
}

const MediaContext=createContext<ReturnType<typeof resources>|null>(null)
export function ThreadMedia({thread,children}:{thread:string,children:ReactNode}){
  const store=useMemo(()=>resources(thread),[thread])
  useEffect(()=>()=>store.close(),[store])
  return <MediaContext.Provider value={store}>{children}</MediaContext.Provider>
}

export function useResource(key?:string,full=false){
  const store=useContext(MediaContext)
  const [result,setResult]=useState<{key:string,value?:Resource,error?:string}>()
  const [attempt,setAttempt]=useState(0)
  useEffect(()=>{
    setResult(undefined)
    if(!key||!store)return
    let current=true
    store.read(key,full).then(value=>{if(current)setResult({key,value})})
      .catch(e=>{if(current)setResult({key,error:errorText(e)})})
    return ()=>{current=false}
  },[store,key,full,attempt])
  const retry=()=>setAttempt(a=>a+1)
  useEffect(()=>{
    if(result?.error)return client.subscribe(event=>{if(event.event==='connection'&&client.status==='online')retry()})
  },[result])
  return {...(result?.key===key?result:undefined),retry}
}

const raster=/^data:image\/(jpeg|jpg|png|gif|webp);base64,/i
export function ImageItem({resource,src,alt}:{resource?:string,src?:string,alt:string}){
  const [open,setOpen]=useState(false)
  const [near,setNear]=useState(false)
  const button=useRef<HTMLButtonElement>(null)
  useEffect(()=>{
    if(!resource||!button.current||near)return
    const observer=new IntersectionObserver(entries=>{
      if(entries.some(e=>e.isIntersecting))setNear(true)
    },{rootMargin:'120px'})
    observer.observe(button.current)
    return ()=>observer.disconnect()
  },[near,resource])
  const thumb=useResource(near?resource:undefined)
  const full=useResource(open?resource:undefined,true)
  const small=thumb.value?.src||src
  const large=full.value?.src||small
  if(!resource&&!raster.test(src||''))return <span className="fileName"><ImageOff/>{alt||'图片已不可用'}</span>
  return <>
    <button ref={button} className="imageBtn" aria-label={thumb.error?'重试加载图片':alt||'查看图片'}
      onClick={()=>thumb.error?thumb.retry():setOpen(true)}>
      {small&&raster.test(small)?<img src={small} alt={alt}/>:thumb.error?<><ImageOff/>重试</>:<span className="mediaLoading"/>}
    </button>
    {open&&<Sheet title={alt||'查看图片'} close={()=>setOpen(false)}>
      {full.error&&<Problem message={full.error} retry={full.retry}/>}
      {resource&&!full.value&&!full.error&&<div className="imageProgress">正在载入大图…</div>}
      {large&&raster.test(large)&&<img className="fullImage" src={large} alt={alt}/>}
    </Sheet>}
  </>
}

export function Gallery({files}:{files:Attachment[]}){
  if(!files.length)return null
  return <div className="gallery">{files.map(({name,resource},i)=>resource?
    <ImageItem key={resource+i} alt={name} resource={resource}/>:
    <span key={i} className="fileName"><FileText/><span className="txt">{name}</span></span>)}</div>
}

export function Preview({resource}:{resource:string}){
  const [open,setOpen]=useState(false)
  const [ready,setReady]=useState(false)
  const {value,error,retry}=useResource(open?resource:undefined,true)
  const loaded=useRef(false)
  const close=()=>{setOpen(false);setReady(false);loaded.current=false}
  return <>
    <button className="previewButton" onClick={()=>setOpen(true)}><PanelsTopLeft/>打开预览<ChevronRight/></button>
    {open&&<Sheet title="预览" close={close}>
      <div className="previewBody">
        {error?<Problem message={error} retry={retry}/>:!ready&&<div className="empty"><RefreshCw/> 正在载入…</div>}
        {value?.html&&<iframe title="交互预览" sandbox="allow-scripts" referrerPolicy="no-referrer" src="/preview.html"
          onLoad={e=>{
            if(loaded.current)return
            loaded.current=true
            e.currentTarget.contentWindow?.postMessage({html:value.html,dark:document.documentElement.dataset.theme==='dark'},'*')
            setReady(true)
          }}/>}
      </div>
    </Sheet>}
  </>
}
