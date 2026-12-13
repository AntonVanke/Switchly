import {createContext,useContext,useEffect,useMemo,useRef,useState,type ReactNode} from 'react'
import {ChevronRight,FileText,Image,ImageOff,PanelsTopLeft,RefreshCw} from 'lucide-react'
import {joinImage, type ImagePart} from './imageTransfer'
import {ZoomImage} from './ZoomImage'
import {client} from './transport'
import type {Attachment,Item} from './data'
import {errorText,Problem,Sheet} from './ui'

type Resource={src?:string,imageVersion?:number,legacy?:boolean,thumbnail?:string,tap?:boolean,text?:string,html?:string}
function resources(threadId:string){
  const tasks=new Map<string,Promise<Resource>>()
  const queue:{start:()=>void,cancel:()=>void}[]=[]
  let active=0,disposed=false
  function advance(){
    if(active<3)queue.shift()?.start()
  }
  function read(key:string,full=false,picture?:string){
    const id=key+(full?':full':'')
    const hit=tasks.get(id)
    if(hit)return hit
    const local=client.local
    const legacy=JSON.stringify([threadId,picture])
    const thumbnail='hd/'+legacy
    const oldKey=legacy+(full?':full':'')
    const cacheKey=thumbnail+(full?':full':'')
    async function load():Promise<Resource>{
      if(picture){
        const src=await local?.image(cacheKey).catch(()=>undefined)
        if(src&&raster.test(src))return {src}
        if(client.status!=='online'){
          const old=await local?.image(oldKey).catch(()=>undefined)
          if(old&&raster.test(old))return {src:old,legacy:true}
        }
      }else{
        const text=await local?.detail(threadId,key).catch(()=>undefined)
        if(text)return {text}
      }
      if(disposed)throw Error('对话已关闭')
      const value:Resource&Partial<ImagePart>=await client.request('resource',
        {threadId,key,full,automatic:!!picture&&!full,imageParts:!!picture&&full},picture?(full?30000:17000):45000)
      if(value.transfer&&full&&picture){
        value.src=await joinImage(value as ImagePart,(transfer,offset)=>{
          if(disposed||client.local!==local)throw Error('对话已关闭')
          return client.request('resource',{threadId,key,transfer,offset,full:true,imageParts:true},30000)
        })
      }
      const hd=value?.imageVersion===2||!!value?.transfer
      if(value?.thumbnail&&raster.test(value.thumbnail)){
        tasks.set(key,Promise.resolve({src:value.thumbnail}))
        void local?.cacheImage(hd?thumbnail:legacy,value.thumbnail).catch(()=>{})
      }
      if(!picture&&value?.text)void local?.rememberDetail(threadId,key,value.text).catch(()=>{})
      if(picture&&value?.src&&raster.test(value.src))void local?.cacheImage(hd?cacheKey:oldKey,value.src).catch(()=>{})
      return value
    }
    const task=new Promise<Resource>((resolve,reject)=>{
      const run=()=>{
        active++
        load().then(value=>{
          if(!value?.src&&!value?.text&&!value?.html&&!value?.tap)throw Error('内容已不可用')
          if(!value.src||full||value.legacy)tasks.delete(id)
          resolve(value)
        }).catch(e=>{tasks.delete(id);reject(e)}).finally(()=>{active--;advance()})
      }
      const job={start:run,cancel:()=>reject(Error('对话已关闭'))}
      if(disposed){job.cancel();return}
      if(full&&active<4){run();return}
      if(full)queue.unshift(job)
      else queue.push(job)
      advance()
    })
    if(tasks.size>=96)tasks.delete(tasks.keys().next().value!)
    tasks.set(id,task)
    return task
  }
  return {read,close(){disposed=true;queue.splice(0).forEach(job=>job.cancel());tasks.clear()}}
}

const MediaContext=createContext<ReturnType<typeof resources>|null>(null)
export function ThreadMedia({thread,children,items,online}:{thread:string,children:ReactNode,items?:Item[],online:boolean}){
  const store=useMemo(()=>resources(thread),[thread])
  const fresh=useRef(items)
  const prefetched=useRef(new Set<string>())
  fresh.current=items
  useEffect(()=>()=>store.close(),[store])
  useEffect(()=>{
    if(!online||!thread)return
    let stopped=false
    let timer:number
    const load=async()=>{
      if(stopped||document.hidden)return
      const next=(fresh.current||[]).slice(-200).reverse().flatMap(item=>{
        const images=(item.attachments||[]).map((f,n)=>({key:f.resource,picture:'user/'+item.id+'/'+n}))
        if(item.kind==='image'||item.category==='image')images.push({key:item.resource,picture:(item.kind==='image'?'image/':'view/')+item.id})
        return images
      }).find(item=>item.key&&!prefetched.current.has(item.key))
      if(next?.key){
        const key=next.key
        prefetched.current.add(key)
        await store.read(key,false,next.picture).catch(()=>{})
      }
      if(!stopped)timer=window.setTimeout(load,next?120:3500)
    }
    const schedule=()=>{clearTimeout(timer);timer=window.setTimeout(load,750)}
    schedule()
    document.addEventListener('visibilitychange',schedule)
    return ()=>{stopped=true;clearTimeout(timer);document.removeEventListener('visibilitychange',schedule)}
  },[thread,online,store])
  return <MediaContext.Provider value={store}>{children}</MediaContext.Provider>
}

export function useResource(key?:string,full=false,picture?:string){
  const store=useContext(MediaContext)
  const [result,setResult]=useState<{key:string,value?:Resource,error?:string}>()
  const [attempt,setAttempt]=useState(0)
  useEffect(()=>{
    setResult(undefined)
    if(!key||!store)return
    let current=true
    store.read(key,full,picture).then(value=>{if(current)setResult({key,value})})
      .catch(e=>{if(current)setResult({key,error:errorText(e)})})
    return ()=>{current=false}
  },[store,key,full,picture,attempt])
  const retry=()=>setAttempt(a=>a+1)
  useEffect(()=>{
    if(result?.error||result?.value?.legacy){
      if(result.value?.legacy&&client.status==='online'){retry();return}
      return client.subscribe(event=>{if(event.event==='connection'&&client.status==='online')retry()})
    }
  },[result])
  return {...(result?.key===key?result:undefined),retry}
}

const raster=/^data:image\/(jpeg|jpg|png|gif|webp);base64,/i
type Picture=Attachment&{picture?:string,src?:string}
function Viewer({images,initial,close}:{images:Picture[],initial:number,close:()=>void}){
  const [index,select]=useState(initial)
  const file=images[index]
  const key=file.picture||file.resource
  const thumb=useResource(file.resource,false,key)
  const full=useResource(file.resource,true,key)
  useEffect(()=>{
    if(full.value?.thumbnail&&thumb.value?.tap)thumb.retry()
  },[full.value?.thumbnail,thumb.value?.tap])
  const src=full.value?.src||thumb.value?.src||file.src
  return <ZoomImage src={src&&raster.test(src)?src:undefined} alt={file.name}
    index={index} total={images.length} select={select} close={close}
    busy={!!file.resource&&!full.value&&!full.error} error={full.error} retry={full.retry}/>
}

export function ImageItem({resource,src,alt,picture,images,position=0}:{resource?:string,src?:string,alt:string,picture?:string,images?:Picture[],position?:number}){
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
  const thumb=useResource(near?resource:undefined,false,picture||resource)
  const small=thumb.value?.src||src
  if(!resource&&!raster.test(src||''))return <span className="fileName"><ImageOff/>{alt||'图片已不可用'}</span>
  return <>
    <button ref={button} className="imageBtn" aria-label={alt||'查看图片'}
      onClick={()=>{if(thumb.error)thumb.retry();setOpen(true)}}>
      {small&&raster.test(small)?<img src={small} alt={alt}/>:thumb.value?.tap?<><Image/>查看图片</>:thumb.error?<><ImageOff/>重试</>:<span className="mediaLoading"/>}
    </button>
    {open&&<Viewer images={images||[{name:alt,resource,src:small,picture}]} initial={position} close={()=>setOpen(false)}/>}
  </>
}

export function Gallery({files,generated=false}:{files:Picture[],generated?:boolean}){
  if(!files.length)return null
  const images=files.filter(f=>!!f.resource||!!f.src)
  let position=0
  return <div className={generated?'generatedImages':'gallery'}>{files.map(({name,resource,picture,src},i)=>resource||src?
    <ImageItem key={picture||(resource||name)+i} src={src} alt={name} resource={resource} picture={picture} images={images} position={position++}/>:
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
