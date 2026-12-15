import {createContext,memo,useContext,useLayoutEffect,useRef} from 'react'
import type {Root,Element as MarkElement} from 'hast'
import Markdown,{type Components} from 'react-markdown'
import remarkGfm from 'remark-gfm'
import {ArrowRight, Check, MessageCircleQuestion, ShieldCheck} from 'lucide-react'
import type {Item,Question} from './data'
import {Problem} from './ui'
import {animate,reducedMotion,usePromptStep} from './motion'
import {Code} from './Code'
import {Gallery,ImageItem,ImageLink,Preview} from './Media'
import {answerFor,answerParts,type AnswerDraft} from './questions'
import {StructuredText} from './StructuredText'

const labels:Record<string,string>={
  accept:'允许本次', acceptForSession:'本次会话允许', decline:'拒绝', cancel:'取消本次执行',
  allow:'允许', deny:'拒绝', approve:'同意', abort:'终止'
}

type Answer = {answers?:Record<string,string[]>, decision?:string}
type Props = {item:Item, disabled:boolean, ended:boolean, submitting:boolean, status?:string, answer:(a:Answer)=>void, saved?:AnswerDraft, edit:(draft:AnswerDraft)=>void}

function Choices({q,selected,select}:{q:Question,selected:string[],select?:(label:string)=>void}){
  const options=new Map(q.options?.map(o=>[o.label.trim(),o]))
  return <>{Array.from(options.values()).map(({label,description})=>{
    const badge=/\s*[（(](?:recommended|推荐)[）)]\s*$/i
    const on=selected.includes(label)
    const content=<>
      <span className={q.multi?'radio multi':'radio'}>{on&&<Check/>}</span>
      <span>{label.replace(badge,'')}{description&&<span className="subtitle">{description}</span>}</span>
      {badge.test(label)&&<span className="tag">推荐</span>}
    </>
    const cls=on?'opt sel':'opt'
    return select?<button className={cls} aria-pressed={on} key={label} onClick={()=>select(label)}>{content}</button>:
      <div className={cls} key={label}>{content}</div>
  })}</>
}

export function Prompt({item,disabled,ended,submitting,status,answer,saved,edit}:Props) {
  const draft:AnswerDraft=saved?.requestId===item.requestId&&saved?saved:
    {step:0,choices:{},notes:{},requestId:item.requestId||''}
  const {choices,notes}=draft
  const step=Math.min(draft.step,Math.max(0,(item.questions?.length??1)-1))
  const box=usePromptStep(step)
  if(!item.requestId||item.answered!==undefined){
    const response=item.answered?.trim()
    const replies=item.questions?.map((_,index)=>answerFor(item,index))||[]
    const mapped=replies.some(Boolean)
    if(ended&&item.kind==='question'&&!response&&!mapped&&item.questions?.length){
      return <details className="question previous archived">
        <summary><span className="row eyebrow"><MessageCircleQuestion/>提问已结束 · {item.questions.length} 题</span></summary>
        {item.questions.map(question=><div key={question.id}>
          <h3>{question.question}</h3>
          {question.options?.map((option,i)=><p key={i}>{option.label}{option.description&&' · '+option.description}</p>)}
        </div>)}
      </details>
    }
    return <section className="question previous">
      <div className="row eyebrow"><MessageCircleQuestion/>{response?'已回答':'提问记录'}</div>
      {item.questions?.map((question,index)=><div key={question.id}>
        {question.question&&<h3>{question.question}</h3>}
        <Choices q={question} selected={replies[index]?.selected?[replies[index]!.selected!]:[]}/>
        {replies[index]?.note&&<div className="row plus"><Check/><span className="replyNote">{replies[index]?.note}</span></div>}
      </div>)}
      {!item.questions?.length&&<h3>{item.title||item.text}</h3>}
      {!mapped&&response&&<div className="row plus"><Check/>{Object.hasOwn(labels,response)?labels[response]:response}</div>}
    </section>
  }
  if(item.kind==='approval'){
    return <section className="question">
      <div className="row eyebrow"><ShieldCheck/>等待确认</div>
      <h3>{item.title||'允许本次操作吗？'}</h3>
      {item.text&&<p className="blurb">{item.text}</p>}
      {item.detail&&<pre className="code">{item.detail}</pre>}
      <div className="cta wrap">{item.decisions?.map(d=>
        <button key={d} disabled={disabled||submitting} className={d==='accept'?'primary':'secondary'} onClick={()=>answer({decision:d})}>{Object.hasOwn(labels,d)?labels[d]:d}</button>
      )}</div>
      {!item.decisions?.length&&<div className="details">请在 Mac 上确认</div>}
    </section>
  }
  const qs=item.questions||[], q=qs[step]
  if(!q)return <Problem message="请在 Mac 上回答此问题"/>
  const selected=choices[q.id]||[]
  const note=notes[q.id]||''
  const placeholder=!q.options?.length?'输入你的回答':q.options.every(o=>/\d+\s*(天|周|月|小时)/.test(o.label))?
    '或输入其他时间范围':selected.length?'补充说明（选填）':'或输入其他回答'
  const submit=()=>{
    if(step<qs.length-1)edit({...draft,step:step+1})
    else answer({answers:Object.fromEntries(qs.map(q=>[q.id,answerParts(q.id,draft)]))})
  }
  return <section className="question" ref={box} inert={submitting} aria-busy={submitting}
    onPointerDown={e=>{
      // On a short screen, blurring the editor restores the composer and
      // moves the button out from under the finger before click is delivered.
      const field=document.activeElement
      if(field instanceof HTMLTextAreaElement&&e.currentTarget.contains(field)&&
         e.target instanceof Element&&e.target.closest('button'))e.preventDefault()
    }}>
    <div className="spread"><div className="row eyebrow"><MessageCircleQuestion/>{q.header||'等你回答'}{q.multi?' · 多选':''}</div><span className="tiny faint">{step+1} / {qs.length}</span></div>
    <h3>{q.question}</h3>
    <Choices q={q} selected={selected} select={label=>{
      const updated=selected.includes(label)?selected.filter(x=>x!==label):q.multi?[...selected,label]:[label]
      edit({...draft,choices:{...choices,[q.id]:updated}})
    }}/>
    <StructuredText rows={1} aria-label="输入回答" className="field" placeholder={placeholder} value={note} edit={v=>edit({...draft,notes:{...notes,[q.id]:v}})}/>
    <div className="cta" onClick={e=>{
      if(e.target instanceof Element&&e.target.closest('button'))box.current?.querySelector('textarea')?.blur()
    }}>{step>0&&<button className="secondary" onClick={()=>edit({...draft,step:step-1})}>上一步</button>}
      <button className="primary" disabled={disabled||submitting||(!selected.length&&!note.trim())} onClick={submit}>
        {status||(step<qs.length-1?<>下一步 <ArrowRight/></>:submitting?'提交中…':'提交回答')}
      </button>
    </div>
  </section>
}

function revealTail(offset:number){
  return ()=> (tree:Root)=>{
    function walk(node:Root|MarkElement){
      if(node.type==='element'&&['code','pre'].includes(node.tagName))return
      for(let i=node.children.length-1;i>=0;i--){
        const child=node.children[i]
        if((child.position?.end.offset??0)<=offset)continue
        if(child.type==='element'){walk(child);continue}
        if(child.type!=='text')continue
        const n=Math.max(0,offset-(child.position?.start.offset??0))
        if(n>=child.value.length)continue
        const span:MarkElement={type:'element',tagName:'span',properties:{className:['freshText']},
          children:[{type:'text',value:child.value.slice(n)}]}
        node.children.splice(i,1,...(n?[{type:'text' as const,value:child.value.slice(0,n)},span]:[span]))
      }
    }
    walk(tree)
  }
}

const MarkdownItem=createContext<Pick<Item,'id'|'blocks'|'imageNames'>>({id:''})

// Stable renderers keep open previews, zoom and expanded code intact on history refresh.
const markdownComponents:Components={
  a:function Link({href,children,node}){
    const {id,imageNames}=useContext(MarkdownItem)
    if(href?.startsWith('switchly-preview:'))return <Preview resource={href.slice(17)}/>
    if(href?.startsWith('switchly-file:')){
      const key=href.slice(14)
      return <ImageLink resource={key} picture={'link/'+id+'/'+(node?.position?.start.offset??key)}
        name={imageNames?.[key]}>{children}</ImageLink>
    }
    return href&&/^https?:\/\//i.test(href)?<a href={href} target="_blank" rel="noreferrer noopener">{children}</a>:<span>{children}</span>
  },
  img:function InlineImage({src,alt,node}){
    const {id,imageNames}=useContext(MarkdownItem)
    const key=src?.startsWith('switchly-image:')?src.slice(15):undefined
    return <ImageItem src={src} picture={'reply/'+id+'/'+(node?.position?.start.offset??src)}
      resource={key} filename={key&&imageNames?.[key]} alt={alt||''}/>
  },
  pre:function CodeBlock({node,children}){
    const {blocks}=useContext(MarkdownItem)
    const code=node?.children[0]
    if(code?.type!=='element'||code.children[0]?.type!=='text') return <pre>{children}</pre>
    const language=String(code.properties.className||'').replace(/^language-/,'')
    const key=language.startsWith('switchly-')?language.slice(9):''
    const block=blocks?.[key]
    return <Code text={code.children[0].value} language={block?.language??language} resource={block?key:undefined} lines={block?.lines}/>
  },
  table:({children})=><div className="tableScroll"><table>{children}</table></div>
}

export const Message=memo(function Message({item,localPhotos}:{item:Item,localPhotos?:File[]}){
  const previous=useRef('')
  const ref=useRef<HTMLDivElement>(null)
  const growing=item.streaming&&!reducedMotion.matches&&item.text.startsWith(previous.current)
  const start=growing?previous.current.length:undefined
  useLayoutEffect(()=>{
    if(item.streaming&&ref.current&&item.text!==previous.current){
      ref.current.querySelectorAll('.freshText').forEach(el=>animate(el,[{opacity:.14},{opacity:1}],190))
    }
    previous.current=item.text
  },[item.streaming,item.text])
  if(item.kind==='user')return <div className="sent">
    {item.attachments&&<Gallery files={item.attachments.map((file,i)=>({...file,picture:'user/'+item.id+'/'+i,local:localPhotos?.[i]}))}/>}
    {item.text&&<div className="bubble">{item.text}</div>}
  </div>
  if(item.kind==='error')return <Problem message={item.text||item.title||'执行失败'}/>
  if(item.kind==='image')return <ImageItem resource={item.resource} picture={'image/'+item.id} src={item.src} alt={item.title||item.text} />
  return <div className={item.streaming?'response stream':'response'} ref={ref}>
    <MarkdownItem.Provider value={item}>
      <Markdown rehypePlugins={start===undefined?[]:[revealTail(start)]} remarkPlugins={[remarkGfm]} skipHtml urlTransform={s=>/^switchly-(image|preview|file):[a-f0-9-]{36}$/i.test(s)||/^https?:\/\//i.test(s)||/^data:image\/(jpeg|jpg|png|webp|gif);base64,/i.test(s)?s:''} components={markdownComponents}>{item.text}</Markdown>
    </MarkdownItem.Provider>
  </div>
})
