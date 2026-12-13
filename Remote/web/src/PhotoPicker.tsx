import {useEffect,useLayoutEffect,useRef,useState} from 'react'
import {Camera,Check,ChevronDown,Eye,ImagePlus,Pencil,X} from 'lucide-react'
import {PhotoEditor,photoTypes,preparePhoto,useFileURL} from './PhotoEditor'
import {useSheet} from './motion'
import {IconButton,Problem,errorText} from './ui'

const android=navigator.userAgent.includes('SwitchlyAndroid/')
type Photo={id:string,file?:File}
const localURL=(id:string,full=false)=>'/local-photo/'+(full?'full/':'thumb/')+id

async function load(photo:Photo){
  if(photo.file)return photo.file
  const res=await fetch(localURL(photo.id,true),{cache:'no-store'})
  if(!res.ok)throw Error('无法读取照片，请从相册重新选择')
  const blob=await res.blob()
  if(!blob.type.startsWith('image/')||!blob.size)throw Error('照片不可用')
  return new File([blob],'照片-'+photo.id.slice(0,6)+'.'+(blob.type.split('/')[1]||'jpg'),{type:blob.type})
}

function Thumbnail({photo,selected,toggle,open}:{photo:Photo,selected:boolean,toggle:()=>void,open:()=>void}){
  const src=useFileURL(photo.file)
  return <div className="photoCell" data-selected={selected}>
    <button onClick={open} aria-label="查看照片">
      <img loading="lazy" decoding="async" src={photo.file?src||undefined:localURL(photo.id)} alt="照片"/>
    </button>
    <button aria-pressed={selected} aria-label={selected?'取消选择':'选择照片'} onClick={toggle}>
      <span className="pickTick">{selected&&<Check/>}</span>
    </button>
  </div>
}

type Props={close:()=>void,add:(files:File[])=>boolean,remaining:number,shot?:File}
export function PhotoPicker({close,add,remaining,shot}:Props){
  const {dialog,dismiss,dragProps}=useSheet(close)
  const library=useRef<HTMLInputElement>(null)
  const camera=useRef<HTMLInputElement>(null)
  const [photos,setPhotos]=useState<Photo[]>(()=>shot?[{id:crypto.randomUUID(),file:shot}]:[])
  const [selected,select]=useState<string[]>([])
  const [error,setError]=useState('')
  const [original,setOriginal]=useState(false)
  const [busy,setBusy]=useState(false)
  const [fetching,setFetching]=useState(false)
  const [viewer,setViewer]=useState<{photo:Photo,file:File,preview:boolean}>()
  const live=useRef(true)
  const max=Math.min(remaining,16)
  const selectedPhotos=selected.map(id=>photos.find(p=>p.id===id)!).filter(Boolean)
  useLayoutEffect(()=>{
    live.current=true
    if(!android)return ()=>{live.current=false}
    const recent=(e:Event)=>{
      const ids=(e as CustomEvent<string[]>).detail
      setPhotos(prev=>[...prev.filter(p=>p.file),...ids.map(id=>({id}))])
    }
    const captured=(e:Event)=>{
      const id=(e as CustomEvent<string>).detail
      setPhotos(prev=>[{id},...prev])
      select(prev=>prev.length<max?[...prev,id]:prev)
    }
    const failed=()=>setError('相机不可用，请从相册选择')
    window.addEventListener('switchly:photos',recent)
    window.addEventListener('switchly:photo',captured)
    window.addEventListener('switchly:camera-error',failed)
    location.assign('switchly://photos')
    return ()=>{
      live.current=false
      window.removeEventListener('switchly:photos',recent)
      window.removeEventListener('switchly:photo',captured)
      window.removeEventListener('switchly:camera-error',failed)
      location.assign('switchly://photos-close')
    }
  },[max])
  const choose=(files:FileList|null)=>{
    if(!files?.length)return
    const entries=Array.from(files).slice(0,max-selected.length).map(file=>({id:crypto.randomUUID(),file}))
    setError(entries.length!==files.length?'最多添加 '+remaining+' 张照片':'')
    setPhotos(prev=>[...entries,...prev])
    select(prev=>[...prev,...entries.map(p=>p.id)])
  }
  const toggle=(id:string)=>{
    if(!selected.includes(id)&&selected.length>=max){setError('最多添加 '+remaining+' 张照片');return}
    setError('')
    select(selected.includes(id)?selected.filter(i=>i!==id):[...selected,id])
  }
  const view=async(photo:Photo,preview=true)=>{
    if(busy)return
    setError('')
    setFetching(true)
    try{setViewer({photo,file:await load(photo),preview})}catch(e){setError(errorText(e))}
    finally{setFetching(false)}
  }
  const submit=async()=>{
    setBusy(true);setError('')
    try{
      const files:File[]=[]
      for(const photo of selectedPhotos){
        if(!live.current)return
        files.push(await preparePhoto(await load(photo),original))
      }
      if(!live.current)return
      if(add(files))close()
      else setError('附件合计不能超过 8 MB')
    }catch(e){setError(errorText(e))}
    finally{setBusy(false)}
  }
  const pick=()=>{const el=library.current!;el.value='';el.click()}
  return <dialog className="sheet photoSheet" ref={dialog} aria-label="最近照片" onCancel={e=>{e.preventDefault();dismiss()}}
    onClick={e=>{if(e.target===dialog.current&&e.clientY<dialog.current.getBoundingClientRect().top)dismiss()}}>
    <div className="handle" {...dragProps}/>
    <div className="panelTitle" {...dragProps}>
      <button onClick={pick} disabled={busy} aria-label="从相册选择">最近照片<ChevronDown/></button>
      <div className="grow"/>
      <button className="addPhotos" disabled={busy||fetching||!selected.length} onClick={()=>void submit()}>{busy?'处理中…':'添加'+(selected.length?' ('+selected.length+')':'')}</button>
      <IconButton icon={X} label="关闭" onClick={dismiss}/>
    </div>
    <input type="file" ref={library} hidden multiple accept={photoTypes} onChange={e=>choose(e.currentTarget.files)}/>
    <input type="file" ref={camera} hidden accept="image/*" capture="environment" onChange={e=>choose(e.currentTarget.files)}/>
    <div className="photoGrid" inert={busy||fetching}>
      <button className="tileAction" onClick={()=>{if(android)location.assign('switchly://camera');else camera.current?.click()}}><Camera/>拍照</button>
      {photos.map(p=><Thumbnail key={p.id} photo={p} selected={selected.includes(p.id)} toggle={()=>toggle(p.id)} open={()=>void view(p)}/>)}
      <button className="tileAction" onClick={pick}><ImagePlus/>{photos.length?'更多照片':'选择照片'}</button>
    </div>
    {error&&<Problem message={error}/>}
    <div className="photoBar">
      <button disabled={!selectedPhotos.length||busy||fetching} onClick={()=>void view(selectedPhotos.at(-1)!)}><Eye/>预览</button>
      <button disabled={!selectedPhotos.length||busy||fetching} onClick={()=>void view(selectedPhotos.at(-1)!,false)}><Pencil/>编辑</button>
      <button aria-pressed={original} disabled={busy} onClick={()=>setOriginal(!original)}><span className="pickTick">{original&&<Check/>}</span>原图</button>
    </div>
    {viewer&&<PhotoEditor file={viewer.file} preview={viewer.preview} label={selected.includes(viewer.photo.id)?'完成':'选用'}
      close={()=>setViewer(undefined)} save={file=>{
        const id=viewer.photo.id
        if(file!==viewer.file)setPhotos(prev=>prev.map(p=>p.id===id?{id,file}:p))
        if(!selected.includes(id))toggle(id)
        setViewer(undefined)
      }}/>}
  </dialog>
}

export function useScreenshot(){
  const [id]=useState(()=>crypto.randomUUID())
  const [shot,setShot]=useState<File>()
  useEffect(()=>{
    const receive=(e:Event)=>{
      const detail=(e as CustomEvent<{chat:string,jpeg:string}>).detail
      if(detail?.chat!==id||document.visibilityState==='hidden'||document.querySelector('dialog[open]'))return
      const bytes=Uint8Array.from(atob(detail.jpeg),v=>v.charCodeAt(0))
      setShot(new File([bytes],'截图-'+Date.now()+'.jpg',{type:'image/jpeg'}))
    }
    window.addEventListener('switchly:screenshot',receive)
    if(android)location.assign('switchly://chat-open')
    return ()=>{
      window.removeEventListener('switchly:screenshot',receive)
      if(android)location.assign('switchly://chat-close')
    }
  },[id])
  useEffect(()=>{
    if(!shot)return
    const timer=setTimeout(()=>setShot(undefined),14000)
    return ()=>clearTimeout(timer)
  },[shot])
  return {id,shot,setShot}
}

export function Screenshot({file,edit,close}:{file:File,edit:()=>void,close:()=>void}){
  const url=useFileURL(file)
  return <div className="shotPopup">
    <button onClick={edit} aria-label="编辑刚刚的截图"><img alt="截图" src={url||undefined}/><span><Pencil/>编辑</span></button>
    <IconButton icon={X} label="忽略截图" onClick={close}/>
  </div>
}
