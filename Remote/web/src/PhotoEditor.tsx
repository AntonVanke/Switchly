import {useEffect,useLayoutEffect,useRef,useState,type PointerEvent} from 'react'
import {Check,Crop,Grid2X2,Pencil,Square,Type,Undo2,X} from 'lucide-react'
import {IconButton,errorText} from './ui'

export const photoTypes='image/png,image/jpeg,image/gif,image/webp'

export function useFileURL(file?:File){
  const [url,setUrl]=useState('')
  useLayoutEffect(()=>{
    if(!file){setUrl('');return}
    const src=URL.createObjectURL(file)
    setUrl(src)
    return ()=>URL.revokeObjectURL(src)
  },[file])
  return url
}

function canvasFile(canvas:HTMLCanvasElement,name:string,quality=.91){
  return new Promise<File>((resolve,reject)=>canvas.toBlob(blob=>blob
    ?resolve(new File([blob],name.replace(/\.[^.]+$/,'')+'.jpg',{type:blob.type}))
    :reject(Error('图片处理失败')),'image/jpeg',quality))
}

async function decode(file:File,size:number){
  const bitmap=await createImageBitmap(file,{imageOrientation:'from-image'}).catch(()=>{throw Error('无法打开这张图片')})
  const scale=Math.min(1,size/Math.max(bitmap.width,bitmap.height))
  const canvas=document.createElement('canvas')
  canvas.width=Math.max(1,Math.round(bitmap.width*scale))
  canvas.height=Math.max(1,Math.round(bitmap.height*scale))
  const context=canvas.getContext('2d')!
  context.fillStyle='white'
  context.fillRect(0,0,canvas.width,canvas.height)
  context.drawImage(bitmap,0,0,canvas.width,canvas.height)
  bitmap.close()
  return canvas
}

export async function preparePhoto(file:File,original:boolean){
  if(photoTypes.split(',').includes(file.type)&&(original||file.size<350000||file.type==='image/gif'))return file
  if(original)return file
  const smaller=await canvasFile(await decode(file,2048),file.name,.87)
  return photoTypes.split(',').includes(file.type)&&file.size<smaller.size?file:smaller
}

const tools=[['pen','画笔',Pencil],['text','文字',Type],['box','方框',Square],['pixel','马赛克',Grid2X2],['crop','裁剪',Crop]] as const
type Tool=typeof tools[number][0]
type Point={x:number,y:number}
type Shape={tool:Tool,points:Point[],color:string,width:number,text?:string}
const colors=[['红色','#ff4949'],['黄色','#ffcd32'],['薄荷绿','#54d7bf'],['白色','#ffffff'],['黑色','#15181b']]
function rect(points:Point[]){
  const a=points[0],b=points.at(-1)!
  return [Math.min(a.x,b.x),Math.min(a.y,b.y),Math.abs(a.x-b.x),Math.abs(a.y-b.y)] as const
}

function render(canvas:HTMLCanvasElement,source:HTMLCanvasElement,edits:Shape[],pending?:Shape){
  canvas.width=source.width;canvas.height=source.height
  const ctx=canvas.getContext('2d')!
  ctx.drawImage(source,0,0)
  for(const shape of pending?[...edits,pending]:edits){
    const {tool,points,color,width}=shape
    const [x,y,w,h]=rect(points)
    ctx.lineWidth=width
    ctx.lineJoin=ctx.lineCap='round'
    ctx.strokeStyle=color
    if(tool==='text'&&shape.text){
      ctx.save()
      ctx.font='600 '+width+'px system-ui, sans-serif'
      ctx.textBaseline='middle'
      ctx.textAlign='center'
      ctx.lineWidth=Math.max(1,width/18)
      ctx.strokeStyle=color==='#15181b'?'#ffffffc0':'#0009'
      ctx.fillStyle=color
      const lines=shape.text.split('\n'),lead=width*1.28
      const max=canvas.width*.94
      const half=Math.min(max,Math.max(...lines.map(line=>ctx.measureText(line).width)))/2
      const cx=Math.max(half,Math.min(canvas.width-half,x))
      const cy=Math.max(0,Math.min(canvas.height-lines.length*lead,y-lines.length*lead/2))
      lines.forEach((line,i)=>{
        ctx.strokeText(line,cx,cy+(i+.5)*lead,max)
        ctx.fillText(line,cx,cy+(i+.5)*lead,max)
      })
      ctx.restore()
    }else if(tool==='pen'){
      ctx.beginPath()
      ctx.moveTo(points[0].x,points[0].y)
      if(points.length===1)ctx.lineTo(points[0].x+.1,points[0].y)
      else points.forEach(p=>ctx.lineTo(p.x,p.y))
      ctx.stroke()
    }else if(tool==='box')ctx.strokeRect(x,y,w,h)
    else if(tool==='crop'&&shape===pending){
      ctx.fillStyle='#0008';ctx.beginPath()
      ctx.rect(0,0,canvas.width,canvas.height);ctx.rect(x,y,w,h);ctx.fill('evenodd')
      ctx.strokeStyle='#fff';ctx.lineWidth=width*.55;ctx.strokeRect(x,y,w,h)
    }else if(w>=2&&h>=2){
      const copy=document.createElement('canvas')
      const pixel=tool==='pixel'?Math.max(10,width*2):1
      copy.width=Math.max(1,Math.round(w/pixel));copy.height=Math.max(1,Math.round(h/pixel))
      copy.getContext('2d')!.drawImage(canvas,x,y,w,h,0,0,copy.width,copy.height)
      if(tool==='crop'){
        canvas.width=copy.width;canvas.height=copy.height;ctx.drawImage(copy,0,0)
      }else{
        ctx.imageSmoothingEnabled=false;ctx.drawImage(copy,x,y,w,h);ctx.imageSmoothingEnabled=true
      }
      copy.width=0
    }
  }
}

type Props={file:File,preview?:boolean,close:()=>void,save:(file:File)=>void,label?:string}
export function PhotoEditor({file,preview=false,close,save,label='完成'}:Props){
  const dialog=useRef<HTMLDialogElement>(null)
  const output=useRef<HTMLCanvasElement>(null)
  const input=useRef<HTMLCanvasElement|null>(null)
  const drag=useRef<Shape|null>(null)
  const frame=useRef(0)
  const [edits,setEdits]=useState<Shape[]>([])
  const [editing,setEditing]=useState(!preview)
  const [tool,setTool]=useState<Tool>('pen')
  const [color,setColor]=useState(colors[0][1])
  const [labelText,setLabelText]=useState('')
  const [fontSize,changeSize]=useState(20)
  const [position,place]=useState<Point>()
  const annotation=():Shape|undefined=>{
    const canvas=output.current
    if(!canvas||!labelText.trim()||tool!=='text')return
    return {tool:'text',color,width:fontSize*canvas.width/Math.max(1,canvas.clientWidth),text:labelText,
      points:[position??{x:canvas.width/2,y:canvas.height/2}]}
  }
  const commit=()=>{
    const note=annotation()
    if(note)redraw([...edits,note])
    setLabelText('');place(undefined)
  }
  const [ready,setReady]=useState(false)
  const [busy,setBusy]=useState(false)
  const [error,setError]=useState('')
  useLayoutEffect(()=>{
    const modal=dialog.current!
    modal.showModal()
    return ()=>{cancelAnimationFrame(frame.current);modal.close()}
  },[])
  useEffect(()=>{
    let live=true
    void decode(file,2560).then(canvas=>{
      if(!live)return
      input.current=canvas
      render(output.current!,canvas,[])
      setReady(true)
    }).catch(e=>{if(live)setError(errorText(e))})
    return ()=>{live=false}
  },[file])
  useLayoutEffect(()=>{
    if(ready&&output.current&&input.current)render(output.current,input.current,edits,annotation())
  },[ready,labelText,color,fontSize,position,tool,edits])
  const point=(e:PointerEvent<HTMLCanvasElement>)=>{
    const c=e.currentTarget,b=c.getBoundingClientRect()
    return {x:Math.round(Math.min(1,Math.max(0,(e.clientX-b.left)/b.width))*c.width),
      y:Math.round(Math.min(1,Math.max(0,(e.clientY-b.top)/b.height))*c.height)}
  }
  const redraw=(next:Shape[])=>{
    cancelAnimationFrame(frame.current)
    drag.current=null
    setEdits(next)
    render(output.current!,input.current!,next)
  }
  const begin=(e:PointerEvent<HTMLCanvasElement>)=>{
    if(!e.isPrimary||!editing||!ready||busy)return
    e.currentTarget.setPointerCapture(e.pointerId)
    if(tool==='text'){place(point(e));return}
    drag.current={tool,color,points:[point(e)],width:Math.max(1,e.currentTarget.width/e.currentTarget.clientWidth*3)}
  }
  const move=(e:PointerEvent<HTMLCanvasElement>)=>{
    if(tool==='text'&&e.currentTarget.hasPointerCapture(e.pointerId)){place(point(e));return}
    const shape=drag.current
    if(!e.isPrimary||!shape)return
    if(shape.tool!=='pen')shape.points.length=1
    shape.points.push(point(e))
    cancelAnimationFrame(frame.current)
    frame.current=requestAnimationFrame(()=>render(output.current!,input.current!,edits,shape))
  }
  const end=(e:PointerEvent<HTMLCanvasElement>)=>{
    const shape=drag.current
    if(!e.isPrimary||!shape)return
    move(e)
    const [,,w,h]=rect(shape.points)
    if(shape.tool!=='pen'&&(w<2||h<2)){redraw(edits);return}
    redraw([...edits,shape])
    if(tool==='crop')setTool('pen')
  }
  const finish=async()=>{
    if(busy||!ready||drag.current)return
    setBusy(true)
    try{save(edits.length||annotation()?await canvasFile(output.current!,file.name):file)}
    catch(e){setError(errorText(e))}
    finally{setBusy(false)}
  }
  return <dialog className="photoEditor" ref={dialog} aria-label={editing?'编辑图片':'预览图片'}
    onCancel={e=>{e.preventDefault();e.stopPropagation();close()}}>
    <div className="spread"><IconButton icon={X} label="关闭图片" onClick={close}/>
      <strong>{editing?tools.find(t=>t[0]===tool)?.[1]:'预览'}</strong>
      <button className="finishPhoto" disabled={busy||!ready} onClick={()=>void finish()}>{label}</button>
    </div>
    <div className="canvasBox">
      <canvas ref={output} onPointerDown={begin} onPointerMove={move} onPointerUp={end}
        onPointerCancel={()=>{if(drag.current)redraw(edits)}}/>
      {!ready&&!error&&<span>正在读取…</span>}
    </div>
    {error&&<div role="alert">{error}</div>}
    {editing?<div className="editorTools">
      {tool==='text'&&<div className="insertText">
        <textarea rows={1} autoFocus placeholder="输入文字，拖动定位" aria-label="图片文字" value={labelText}
          onChange={e=>setLabelText(e.target.value)}/>
        <input type="range" min="12" max="44" aria-label="字号" value={fontSize} onChange={e=>changeSize(Number(e.target.value))}/>
        <IconButton icon={Check} label="添加文字" disabled={!labelText.trim()} onClick={commit}/>
      </div>}
      {(tool==='pen'||tool==='box'||tool==='text')&&<div className="swatches">{colors.map(([name,c])=>
        <button key={c} aria-label={name} style={{background:c}} aria-pressed={color===c} onClick={()=>setColor(c)} />)}</div>}
      {tool==='crop'&&<span>拖动选择保留区域</span>}
      {tool==='pixel'&&<span>拖动选择遮挡区域</span>}
      <div className="spread">
        {tools.map(([value,name,Icon])=><button key={value} aria-pressed={tool===value}
          onClick={()=>{if(tool==='text')commit();setTool(value)}}><Icon/>{name}</button>)}
        <button disabled={!edits.length&&!labelText} onClick={()=>{if(labelText){setLabelText('');place(undefined)}else redraw(edits.slice(0,-1))}}><Undo2/>撤销</button>
      </div>
    </div>:<button className="goEdit" onClick={()=>setEditing(true)}><Pencil/>编辑</button>}
  </dialog>
}
