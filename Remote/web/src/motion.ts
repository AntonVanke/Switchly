import {useLayoutEffect,useRef,type PointerEvent,type MouseEvent} from 'react'

const preference=matchMedia('(prefers-reduced-motion:reduce)')
export const reducedMotion={
  get matches(){return preference.matches||document.documentElement.hasAttribute('data-reduce-motion')}
}
const glide='cubic-bezier(.21,.82,.23,1)'
const settle='cubic-bezier(.18,.87,.31,1.08)'
export function animate(el:Element|null,frames:Keyframe[],duration:number,easing=glide){
  if(el&&!reducedMotion.matches&&el.animate)return el.animate(frames,{duration,easing})
}

export function transitionTheme(){
  animate(document.getElementById('root'),[{opacity:.78},{opacity:1}],180)
  requestAnimationFrame(()=>animate(document.querySelector('.settings :is(.lucide-moon,.lucide-sun)'),
    [{transform:'rotate(-28deg)'},{transform:'none'}],265,settle))
}

export function useSheet(close:()=>void){
  const dialog=useRef<HTMLDialogElement>(null)
  const dismissing=useRef(false)
  const drag=useRef<{y:number,at:number,id:number}|null>(null)
  useLayoutEffect(()=>{
    const el=dialog.current!
    el.showModal()
    return ()=>{el.close();el.getAnimations?.().forEach(a=>a.cancel())}
  },[])
  const dismiss=()=>{
    const el=dialog.current
    if(!el||dismissing.current)return
    dismissing.current=true
    const from=getComputedStyle(el).transform
    el.classList.add('leaving')
    const exit=animate(el,[{transform:from},{transform:'translateY(105%)'}],265)
    if(exit)exit.finished.then(()=>{if(dialog.current===el)close()}).catch(()=>{})
    else close()
  }
  const move=(e:PointerEvent)=>{
    if(drag.current?.id!==e.pointerId)return
    const dy=Math.max(0,e.clientY-drag.current.y)
    dialog.current!.style.transform='translateY('+dy+'px)'
  }
  const release=(e:PointerEvent)=>{
    if(drag.current?.id!==e.pointerId)return
    const el=dialog.current!,dy=e.clientY-drag.current.y
    const speed=dy/Math.max(1,performance.now()-drag.current.at)
    drag.current=null
    if(e.type==='pointerup'&&(dy>Math.min(110,el.offsetHeight*.26)||dy>26&&speed>.65)){
      dismiss()
    }else{
      const from=el.style.transform
      el.style.removeProperty('transform')
      if(from)animate(el,[{transform:from},{transform:'none'}],275,settle)
    }
  }
  const dragProps={
    onPointerDown:(e:PointerEvent<HTMLElement>)=>{
      if(!e.isPrimary||e.button!==0||dismissing.current||(e.target as Element).closest('button'))return
      const el=dialog.current!
      el.getAnimations?.().filter(a=>a instanceof CSSAnimation&&a.animationName==='sheetIn').forEach(a=>a.finish())
      e.currentTarget.setPointerCapture(e.pointerId)
      drag.current={y:e.clientY,at:performance.now(),id:e.pointerId}
    },
    onPointerMove:move,onPointerUp:release,onPointerCancel:release,onLostPointerCapture:release
  }
  return {dialog,dismiss,dragProps}
}

const folding=new WeakMap<HTMLDetailsElement,Animation>()
export function toggleOperation(e:MouseEvent<HTMLElement>){
  if(reducedMotion.matches||!e.currentTarget.animate)return
  e.preventDefault()
  const el=e.currentTarget.parentElement as HTMLDetailsElement
  const expanding=el.dataset.open==='false'||(!el.open&&!folding.has(el))
  const start=el.getBoundingClientRect().height
  folding.get(el)?.cancel()
  el.open=true
  el.dataset.open=String(expanding)
  const end=expanding?el.offsetHeight:e.currentTarget.offsetHeight
  const effect=animate(el,[{height:start+'px'},{height:end+'px'}],300)!
  folding.set(el,effect)
  animate(e.currentTarget.nextElementSibling,[{opacity:expanding?0:1,transform:expanding?'translateY(-6px)':'none'},
    {opacity:expanding?1:0,transform:expanding?'none':'translateY(-6px)'}],expanding?240:170)
  effect.finished.then(()=>{
    if(folding.get(el)!==effect)return
    el.open=expanding
    delete el.dataset.open
    folding.delete(el)
  }).catch(()=>{})
}

export function usePromptStep(step:number){
  const box=useRef<HTMLElement>(null)
  const previous=useRef(step)
  const height=useRef(0)
  useLayoutEffect(()=>{
    const el=box.current
    if(!el)return
    if(step!==previous.current){
      animate(el,[{height:height.current+'px'},{height:el.offsetHeight+'px'}],230)
      animate(el,[{transform:'translateX('+(step>previous.current?12:-12)+'px)',opacity:.45},
        {transform:'none',opacity:1}],245)
    }
    previous.current=step
    height.current=el.offsetHeight
  })
  return box
}
