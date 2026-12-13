import {useLayoutEffect,useRef,type ComponentPropsWithoutRef,type RefObject} from 'react'
import {continueList,numberLines,type Edit} from './lists'

type Input=HTMLTextAreaElement
type Props=Omit<ComponentPropsWithoutRef<'textarea'>,'value'|'onChange'>&{
  value:string,edit:(value:string)=>void,inputRef?:RefObject<Input|null>
}

function apply(field:Input,edit:(value:string)=>void,{text,caret}:Edit){
  edit(text)
  queueMicrotask(()=>{
    if(field.value===text){
      field.setSelectionRange(caret,caret)
      if(caret===text.length)field.scrollTop=field.scrollHeight
    }
  })
}

export function toggleNumbers(field:Input,edit:(value:string)=>void){
  const next=numberLines(field.value,field.selectionStart,field.selectionEnd)
  field.focus({preventScroll:true})
  apply(field,edit,next)
}

export function StructuredText({inputRef,value,edit,onKeyDown,...props}:Props){
  const own=useRef<Input>(null)
  const ref=inputRef||own
  const plain=useRef(false)
  useLayoutEffect(()=>{
    const field=ref.current!
    const insert=(event:InputEvent)=>{
      if(!event.cancelable||event.isComposing||plain.current||
         !['insertLineBreak','insertParagraph'].includes(event.inputType))return
      const next=continueList(field.value,field.selectionStart,field.selectionEnd)
      if(next){event.preventDefault();apply(field,edit,next)}
    }
    field.addEventListener('beforeinput',insert)
    return ()=>field.removeEventListener('beforeinput',insert)
  },[ref,edit])
  return <textarea {...props} ref={ref} value={value}
    onKeyDown={e=>{plain.current=e.shiftKey&&e.key==='Enter';onKeyDown?.(e)}}
    onKeyUp={()=>{plain.current=false}}
    onChange={e=>{
      const event=e.nativeEvent as InputEvent
      const field=e.currentTarget
      const start=field.selectionStart-1
      const end=start+value.length+1-field.value.length
      if(!event.isComposing&&!plain.current&&start>=0&&end>=start&&
        ['insertLineBreak','insertParagraph','insertText'].includes(event.inputType)&&
        field.value===value.slice(0,start)+'\n'+value.slice(end)){
        const next=continueList(value,start,end)
        if(next){apply(field,edit,next);return}
      }
      edit(field.value)
    }}/>
}
