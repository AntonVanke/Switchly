import {useLayoutEffect,useRef,useState,type PointerEvent as Touch} from 'react'
import {ChevronLeft,ChevronRight,Download,Minus,Plus,RefreshCw,X} from 'lucide-react'
import {IconButton} from './ui'

type Point={x:number,y:number}
type View=Point&{scale:number}
const start={scale:1,x:0,y:0}
const clamp=(n:number,max:number)=>Math.min(max,Math.max(-max,n))
function center(points:Map<number,Point>){
  const [a,b]=points.values()
  return b?{x:(a.x+b.x)/2,y:(a.y+b.y)/2,d:Math.hypot(b.x-a.x,b.y-a.y)}:{...a,d:0}
}

type Props={
  src?:string,alt:string,busy:boolean,error?:string,retry:()=>void,close:()=>void,
  index:number,total:number,select:(i:number)=>void,save?:()=>void
}

export function ZoomImage({src,alt,busy,error,retry,close,index,total,select,save}:Props){
  const dialog=useRef<HTMLDialogElement>(null)
  const stage=useRef<HTMLDivElement>(null)
  const image=useRef<HTMLImageElement>(null)
  const state=useRef<View>(start)
  const points=useRef(new Map<number,Point>())
  const down=useRef<Point|undefined>(undefined)
  const tapped=useRef<{at:number,p:Point}|undefined>(undefined)
  const [scale,showScale]=useState(1)
  const [failed,setFailed]=useState(false)
  function paint(v:View){
    const box=stage.current!,img=image.current
    if(!img)return
    const x=clamp(v.x,Math.max(0,(img.offsetWidth*v.scale-box.clientWidth)/2))
    const y=clamp(v.y,Math.max(0,(img.offsetHeight*v.scale-box.clientHeight)/2))
    state.current={x,y,scale:v.scale}
    img.style.transform='translate3d('+x+'px,'+y+'px,0) scale('+v.scale+')'
    showScale(Math.round(v.scale*100)/100)
  }
  function zoom(target:number,at:Point={x:0,y:0},delta:Point={x:0,y:0}){
    const prev=state.current,scale=Math.max(1,Math.min(10,target)),ratio=scale/prev.scale
    paint({scale,x:at.x+(prev.x-at.x)*ratio+delta.x,y:at.y+(prev.y-at.y)*ratio+delta.y})
  }
  function point(e:Touch){
    const r=stage.current!.getBoundingClientRect()
    return {x:e.clientX-r.left-r.width/2,y:e.clientY-r.top-r.height/2}
  }
  function begin(e:Touch<HTMLDivElement>){
    e.currentTarget.setPointerCapture(e.pointerId)
    const p=point(e),list=points.current
    list.set(e.pointerId,p)
    down.current=list.size===1?p:undefined
    if(list.size!==1)tapped.current=undefined
  }
  function move(e:Touch){
    const list=points.current
    if(!list.has(e.pointerId))return
    const before=center(list)
    list.set(e.pointerId,point(e))
    const after=center(list)
    zoom(state.current.scale*(before.d?after.d/before.d:1),before,{x:after.x-before.x,y:after.y-before.y})
  }
  function end(e:Touch){
    if(!points.current.delete(e.pointerId))return
    const p=point(e),from=down.current
    down.current=undefined
    if(e.type!=='pointerup'||!from||points.current.size)return
    const dx=p.x-from.x,dy=p.y-from.y
    if(state.current.scale===1&&Math.abs(dx)>56&&Math.abs(dx)>Math.abs(dy)*1.5){
      const next=index+(dx<0?1:-1)
      if(next>=0&&next<total)select(next)
    }else if(state.current.scale===1&&dy>90&&dy>Math.abs(dx)*1.5)close()
    else if(Math.hypot(dx,dy)<10){
      const now=performance.now(),last=tapped.current
      if(last&&now-last.at<310&&Math.hypot(p.x-last.p.x,p.y-last.p.y)<36){
        zoom(state.current.scale>1?1:2.5,p);tapped.current=undefined
      }else tapped.current={at:now,p}
    }
  }
  useLayoutEffect(()=>{
    const node=dialog.current!
    node.showModal()
    const size=new ResizeObserver(()=>paint(state.current))
    size.observe(stage.current!)
    return ()=>{size.disconnect();node.close()}
  },[])
  useLayoutEffect(()=>{state.current=start;paint(start);tapped.current=undefined},[index])
  useLayoutEffect(()=>setFailed(false),[src])
  return <dialog className="zoomImage" ref={dialog} aria-label={alt||'查看图片'}
    onCancel={e=>{e.preventDefault();close()}} onKeyDown={e=>{
      if(e.key==='ArrowLeft'&&index>0)select(index-1)
      if(e.key==='ArrowRight'&&index+1<total)select(index+1)
      if(e.key==='+'||e.key==='=')zoom(scale*1.6)
      if(e.key==='-')zoom(scale/1.6)
    }}>
    <div className="zoomStage" ref={stage} onPointerDown={begin} onPointerMove={move} onPointerUp={end}
      onPointerCancel={end} onLostPointerCapture={end} onWheel={e=>zoom(scale*(e.deltaY>0?.85:1.18))}>
      {src&&<img draggable={false} src={src} ref={image} alt={alt} onError={()=>setFailed(true)} onLoad={()=>paint(state.current)}/>}
    </div>
    <header><span className="txt">{total>1?(index+1)+' / '+total:alt}</span>
      {busy&&<RefreshCw className="spinning" aria-label="加载高清图片"/>}
      {save&&!failed&&<IconButton label="保存原图" icon={Download} onClick={save}/>}
      <IconButton label="关闭" icon={X} onClick={close}/></header>
    <footer>
      {(error||failed)&&<button className="zoomRetry" onClick={()=>{setFailed(false);retry()}}><RefreshCw/>{error||'重新载入'}</button>}
      <div className="zoomTools">
        {total>1&&<IconButton icon={ChevronLeft} label="上一张" disabled={!index} onClick={()=>select(index-1)}/>}
        <IconButton icon={Minus} label="缩小" disabled={scale<=1||!src} onClick={()=>zoom(scale/1.6)}/>
        <button aria-label="还原尺寸" onClick={()=>zoom(1)}>{Math.round(scale*100)}%</button>
        <IconButton icon={Plus} label="放大" disabled={scale>=10||!src} onClick={()=>zoom(scale*1.6)}/>
        {total>1&&<IconButton icon={ChevronRight} label="下一张" disabled={index===total-1} onClick={()=>select(index+1)}/>}
      </div>
    </footer>
  </dialog>
}
