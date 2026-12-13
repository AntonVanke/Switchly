import {useEffect,useMemo,useState} from 'react'
import {ChevronDown,ChevronUp,Copy} from 'lucide-react'
import {useResource} from './Media'
import {Problem} from './ui'

type Syntax=typeof import('./syntax')
let syntax:Syntax|undefined

function Highlight({text,language}:{text:string,language:string}){
  const [library,setLibrary]=useState(syntax)
  useEffect(()=>{
    if(!language||library)return
    let mounted=true
    import('./syntax').then(module=>{syntax=module;if(mounted)setLibrary(module)}).catch(()=>{})
    return ()=>{mounted=false}
  },[library,language])
  const rendered=useMemo(()=>library?.highlight(text.slice(0,80000),language),[library,language,text])
  return rendered===undefined?<pre>{text}</pre>:<pre>
    <span dangerouslySetInnerHTML={{__html:rendered}}/>{text.slice(80000)}
  </pre>
}

type Props={text:string,language:string,resource?:string,lines?:number,activity?:boolean}
export function Code({text,language,resource,lines,activity}:Props) {
  const [opened,setOpened]=useState(false)
  const [label,setLabel]=useState('复制')
  const {value,error,retry}=useResource(opened?resource:undefined,true)
  const content=value?.text??text
  const toggle=resource&&<button className="link" aria-expanded={opened} onClick={()=>setOpened(!opened)}>
    {opened?<><ChevronUp/>收起</>:<><ChevronDown/>展开{lines?' '+lines+' 行':''}</>}
  </button>
  const copy=(!resource||value)&&<button className="link" onClick={async()=>{
    try {await navigator.clipboard.writeText(content);setLabel('已复制')}
    catch {setLabel('请长按复制')}
    setTimeout(()=>setLabel('复制'),1800)
  }}><Copy/>{label}</button>
  return <div className={activity?'activityCode':'code'}>
    {!activity&&<div className="spread codeTools"><span className="muted txt">{language||'代码'}</span>{copy}</div>}
    {activity&&resource&&!opened?<span>{text}</span>:
      <Highlight language={language.toLowerCase().split(' ')[0]} text={content}/>}
    {opened&&!value&&(error?<Problem message={error} retry={retry}/>:<span className="muted">正在载入…</span>)}
    {resource&&<div className="spread codeTools">{toggle}{activity&&copy}</div>}
  </div>
}
