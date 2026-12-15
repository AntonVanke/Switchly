import {createContext,useCallback,useContext,useEffect,useMemo,useRef,useState,type ReactNode} from 'react'
import {ChevronRight,FileText,Image,ImageOff,PanelsTopLeft,RefreshCw} from 'lucide-react'
import {joinImage, type ImagePart} from './imageTransfer'
import {saveImage} from './saveImage'
import {ZoomImage} from './ZoomImage'
import {useFileURL} from './PhotoEditor'
import {client} from './transport'
import type {Attachment,Item} from './data'
import {errorText,Problem,Sheet} from './ui'

type Resource={src?:string,filename?:string,imageVersion?:number,legacy?:boolean,thumbnail?:string,tap?:boolean,text?:string,html?:string}
const imageHeader=/^data:image\/(jpeg|jpg|png|gif|webp|svg\+xml);base64,(?=[A-Za-z0-9+/])/i

// WebView may intercept data: URLs. Keep them in the encrypted cache and render only local blobs.
function imageFile(src:string){
  const header=imageHeader.exec(src)
  if(!header)return
  const format=header[1].toLowerCase()
  const type='image/'+(format==='jpg'?'jpeg':format)
  try{
    const chunks:Uint8Array<ArrayBuffer>[]=[]
    for(let start=header[0].length;start<src.length;start+=65536){
      const raw=atob(src.slice(start,start+65536))
      const bytes=new Uint8Array(raw.length)
      for(let i=0;i<raw.length;i++)bytes[i]=raw.charCodeAt(i)
      chunks.push(bytes)
    }
    return new File(chunks,'image',{type})
  }catch{return}
}

function useImage(src?:string,local?:File){
  const file=useMemo(()=>src?imageFile(src):undefined,[src])
  const url=useFileURL(file||local)
  return {url,file,invalid:!!src&&!file&&!local}
}

async function cached(load:Promise<string|undefined>|undefined){
  if(!load)return
  let timer:number|undefined
  try{
    return await Promise.race([load,new Promise<undefined>(resolve=>{
      timer=window.setTimeout(()=>resolve(undefined),client.status==='online'?650:2500)
    })])
  }catch{return}
  finally{clearTimeout(timer)}
}

function resources(threadId:string){
  const tasks=new Map<string,Promise<Resource>>()
  const thumbnails=new Map<string,Resource>()
  const requested=new Set<string>()
  const bypass=new Set<string>()
  const queue:{start:()=>void,cancel:()=>void,full:boolean}[]=[]
  let active=0,disposed=false
  function remember(key:string,value:Resource){
    if(disposed)return
    thumbnails.delete(key)
    if(thumbnails.size>=96)thumbnails.delete(thumbnails.keys().next().value!)
    thumbnails.set(key,value)
  }
  function advance(){
    while(queue.length&&active<(queue[0].full?4:3))queue.shift()!.start()
  }
  function invalidate(key:string,full:boolean){
    if(!full)thumbnails.delete(key)
    bypass.add(key+(full?':full':''))
  }
  function read(key:string,full=false,picture?:string){
    const id=key+(full?':full':'')
    if(picture&&!full)requested.add(key)
    const hit=tasks.get(id)
    if(hit)return hit
    const thumbnailHit=picture&&!full&&thumbnails.get(key)
    if(thumbnailHit)return Promise.resolve(thumbnailHit)
    const local=client.local
    const legacy=JSON.stringify([threadId,picture])
    const thumbnail='hd/'+legacy
    const oldKey=legacy+(full?':full':'')
    const cacheKey=thumbnail+(full?':full':'')
    async function load():Promise<Resource>{
      if(picture&&!bypass.has(id)){
        const src=await cached(local?.image(cacheKey))
        if(src&&imageHeader.test(src))return {src}
        if(client.status!=='online'){
          const old=await cached(local?.image(oldKey))
          if(old&&imageHeader.test(old))return {src:old,legacy:true}
        }
      }else if(!picture){
        const text=await cached(local?.detail(threadId,key))
        if(text)return {text}
      }
      if(disposed||client.local!==local)throw Error('对话已关闭')
      const value:Resource&Partial<ImagePart>=await client.request('resource',
        {threadId,key,full,automatic:!!picture&&!full,imageParts:!!picture&&full},picture?(full?30000:17000):45000)
      if(value?.transfer&&full&&picture){
        value.src=await joinImage(value as ImagePart,(transfer,offset)=>{
          if(disposed||client.local!==local)throw Error('对话已关闭')
          return client.request('resource',{threadId,key,transfer,offset,full:true,imageParts:true},30000)
        })
      }
      if(disposed||client.local!==local)throw Error('对话已关闭')
      if(picture&&!imageHeader.test(value?.src||'')&&!(value?.tap&&!full))throw Error('图片已不可用')
      const hd=value?.imageVersion===2||!!value?.transfer
      // Some desktop versions return only the requested original. Reuse a small
      // one after the explicit tap without keeping large originals in the feed.
      const preview=value.thumbnail||(full&&thumbnails.get(key)?.tap&&value.src&&value.src.length<=384*1024?value.src:undefined)
      if(preview&&imageHeader.test(preview)){
        remember(key,{src:preview})
        void local?.cacheImage(hd?thumbnail:legacy,preview).catch(()=>{})
      }
      if(!picture&&value?.text)void local?.rememberDetail(threadId,key,value.text).catch(()=>{})
      if(picture&&value?.src&&imageHeader.test(value.src))void local?.cacheImage(hd?cacheKey:oldKey,value.src).catch(()=>{})
      return value
    }
    const task=new Promise<Resource>((resolve,reject)=>{
      const run=()=>{
        active++
        load().then(value=>{
          if(!value?.src&&!value?.text&&!value?.html&&!value?.tap)throw Error('内容已不可用')
          bypass.delete(id)
          if(picture&&!full&&!value.legacy){
            const ready=thumbnails.get(key)
            if(value.tap&&ready?.src)value=ready
            else remember(key,value)
          }
          resolve(value)
        }).catch(reject).finally(()=>{tasks.delete(id);active--;advance()})
      }
      const job={full,start:run,cancel:()=>reject(Error('对话已关闭'))}
      if(disposed){job.cancel();return}
      if(full)queue.unshift(job)
      else queue.push(job)
      advance()
    })
    tasks.set(id,task)
    return task
  }
  return {read,invalidate,requested,close(){disposed=true;queue.splice(0).forEach(job=>job.cancel());tasks.clear();thumbnails.clear();bypass.clear();requested.clear()}}
}

const MediaContext=createContext<ReturnType<typeof resources>|null>(null)
export function ThreadMedia({thread,children,items,online}:{thread:string,children:ReactNode,items?:Item[],online:boolean}){
  const store=useMemo(()=>resources(thread),[thread])
  const fresh=useRef(items)
  fresh.current=items
  useEffect(()=>()=>store.close(),[store])
  useEffect(()=>{
    if(!online||!thread)return
    let stopped=false,loading=false
    let timer:number
    const load=async()=>{
      if(stopped||loading||document.hidden)return
      const next=(fresh.current||[]).slice(-200).reverse().flatMap(item=>{
        const images=(item.attachments||[]).map((f,n)=>({key:f.resource,picture:'user/'+item.id+'/'+n}))
        if(item.kind==='image'||item.category==='image')images.push({key:item.resource,picture:(item.kind==='image'?'image/':'view/')+item.id})
        return images
      }).find(item=>item.key&&!store.requested.has(item.key))
      if(next?.key){
        const key=next.key
        loading=true
        await store.read(key,false,next.picture).catch(()=>{})
        loading=false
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
    let current=true,timer:number|undefined
    // A live history row may arrive before its image is readable. Only retry
    // thumbnail reads here. Opening the original still requires a tap.
    const delays=picture&&!full?[550,1700]:[]
    const read=(n:number)=>{
      store.read(key,full,picture).then(value=>{if(current)setResult({key,value})})
        .catch(e=>{
          if(!current)return
          if(n<delays.length&&client.status==='online'){
            timer=window.setTimeout(()=>read(n+1),delays[n])
          }else setResult({key,error:errorText(e)||'载入失败'})
        })
    }
    read(0)
    return ()=>{current=false;clearTimeout(timer)}
  },[store,key,full,picture,attempt])
  const reload=useCallback(()=>setAttempt(a=>a+1),[])
  const retry=useCallback(()=>{if(key&&picture)store?.invalidate(key,full);reload()},[store,key,picture,full,reload])
  useEffect(()=>{
    if(result?.error||result?.value?.legacy){
      if(result.value?.legacy&&client.status==='online'){reload();return}
      return client.subscribe(event=>{if(event.event==='connection'&&client.status==='online')reload()})
    }
  },[result])
  return {...(result?.key===key?result:undefined),retry,reload}
}

type Picture=Attachment&{picture?:string,src?:string,local?:File,filename?:string,link?:boolean}
function Viewer({images,initial,close}:{images:Picture[],initial:number,close:()=>void}){
  const [selected,select]=useState(initial)
  const index=Math.min(selected,images.length-1)
  const file=images[index]
  const key=file.picture||file.resource
  const thumb=useResource(file.link?undefined:file.resource,false,key)
  const full=useResource(file.resource,true,key)
  const src=full.value?.src||thumb.value?.src||(imageHeader.test(file.src||'')?file.src:undefined)
  const image=useImage(src,file.local)
  const filename=full.value?.filename||file.filename
  const original=image.file
  return <ZoomImage src={image.url||undefined} alt={file.link&&filename?filename:file.name}
    save={original&&filename&&full.value?.src?()=>saveImage(original,filename):undefined}
    index={index} total={images.length} select={select} close={close}
    busy={!!file.resource&&!full.value&&!full.error}
    error={full.error||(image.invalid?'图片无法显示':undefined)} retry={full.retry}/>
}

export function ImageLink({resource,picture,name,children}:{resource:string,picture:string,name?:string,children:ReactNode}){
  const [open,setOpen]=useState(false)
  return <>
    <button className="imageLink" onClick={()=>setOpen(true)}>{children}</button>
    {open&&<Viewer images={[{resource,picture,name:name||'查看图片',filename:name,link:true}]} initial={0} close={()=>setOpen(false)}/>}
  </>
}

export function ImageItem({resource,src,alt,picture,filename,local,images,position=0}:{resource?:string,src?:string,alt:string,picture?:string,filename?:string,local?:File,images?:Picture[],position?:number}){
  const [open,setOpen]=useState(false)
  const [near,setNear]=useState(false)
  const [broken,setBroken]=useState('')
  const repaired=useRef<string|undefined>(undefined)
  const button=useRef<HTMLButtonElement>(null)
  useEffect(()=>{
    const node=button.current
    if(!resource||!node||near)return
    if(typeof IntersectionObserver==='undefined'){setNear(true);return}
    const observer=new IntersectionObserver(entries=>{
      if(entries.some(e=>e.isIntersecting))setNear(true)
    },{rootMargin:'120px'})
    observer.observe(node)
    const visible=()=>{
      const box=node.getBoundingClientRect()
      if(box.width&&box.height&&box.bottom>=-120&&box.top<=innerHeight+120&&box.right>=-120&&box.left<=innerWidth+120)setNear(true)
    }
    const timer=window.setTimeout(visible,250)
    window.addEventListener('switchly:resume',visible)
    document.addEventListener('visibilitychange',visible)
    return ()=>{
      observer.disconnect()
      clearTimeout(timer)
      window.removeEventListener('switchly:resume',visible)
      document.removeEventListener('visibilitychange',visible)
    }
  },[near,resource])
  const thumb=useResource(near?resource:undefined,false,picture||resource)
  const small=thumb.value?.src||(imageHeader.test(src||'')?src:undefined)
  const image=useImage(small,local)
  const failed=image.invalid||!!image.url&&image.url===broken
  useEffect(()=>{
    if(!resource||!failed||!thumb.value?.src||repaired.current===resource)return
    const repair=()=>{
      if(client.status!=='online'||repaired.current===resource)return
      repaired.current=resource
      thumb.retry()
    }
    if(client.status==='online'){repair();return}
    return client.subscribe(event=>{if(event.event==='connection')repair()})
  },[resource,failed,thumb.value?.src,thumb.retry])
  if(!resource&&!small&&!local)return <span className="fileName"><ImageOff/>{alt||'图片已不可用'}</span>
  return <>
    <button ref={button} className="imageBtn" aria-label={alt||'查看图片'}
      onClick={()=>{setNear(true);if(thumb.error||failed)thumb.retry();setOpen(true)}}>
      {image.url&&!failed?<img src={image.url} alt={alt} onError={()=>setBroken(image.url)}/>:thumb.value?.tap?<><Image/>查看图片</>:thumb.error||failed?<><ImageOff/>重试</>:<span className="mediaLoading" role="status" aria-label="正在加载图片"><Image/></span>}
    </button>
    {open&&<Viewer images={images||[{name:alt,resource,src:small,picture,local,filename}]} initial={position}
      close={()=>{setOpen(false);if(thumb.value?.tap)thumb.reload()}}/>}
  </>
}

export function Gallery({files,generated=false}:{files:Picture[],generated?:boolean}){
  if(!files.length)return null
  const images=files.filter(f=>!!f.resource||!!f.src||!!f.local)
  let position=0
  return <div className={generated?'generatedImages':'gallery'}>{files.map(({name,resource,picture,src,local},i)=>resource||src||local?
    <ImageItem key={picture||(resource||name)+i} src={src} local={local} alt={name} resource={resource} picture={picture} images={images} position={position++}/>:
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
