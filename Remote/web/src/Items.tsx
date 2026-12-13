import {memo, useState} from 'react'
import Markdown from 'react-markdown'
import remarkGfm from 'remark-gfm'
import {ArrowRight, Check, Copy, MessageCircleQuestion, ShieldCheck, Terminal} from 'lucide-react'
import type {Item,Question} from './data'
import {Problem,Sheet} from './ui'

const labels:Record<string,string>={
  accept:'允许本次', acceptForSession:'本次会话允许', decline:'拒绝', cancel:'取消本次执行',
  allow:'允许', deny:'拒绝', approve:'同意', abort:'终止'
}

type Answer = {answers?:Record<string,string[]>, decision?:string}
type Props = {item:Item, disabled:boolean, answer:(a:Answer)=>void}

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

export function Prompt({item,disabled,answer}:Props) {
  const [step,setStep]=useState(0)
  const [notes,setNotes]=useState<Record<string,string>>({})
  const [choices,setChoices]=useState<Record<string,string[]>>({})
  if(!item.requestId||item.answered!==undefined){
    const response=item.answered?.trim()
    const replies=response?.split('\n')||[]
    const mapped=item.questions?.length===replies.length
    return <section className="question previous">
      <div className="row eyebrow"><MessageCircleQuestion/>{response?'已回答':'提问记录'}</div>
      {item.questions?.map((question,index)=><div key={question.id}>
        <h3>{question.question}</h3>
        <Choices q={question} selected={mapped?[replies[index]]:item.questions?.length===1?replies:[]}/>
        {mapped&&<div className="row plus"><Check/>{replies[index]}</div>}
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
        <button key={d} disabled={disabled} className={d==='accept'?'primary':'secondary'} onClick={()=>answer({decision:d})}>{Object.hasOwn(labels,d)?labels[d]:d}</button>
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
    if(step<qs.length-1)setStep(step+1)
    else answer({answers:Object.fromEntries(qs.map(question=>{
      const extra=notes[question.id]?.trim()
      return [question.id,[...(choices[question.id]||[]),...(extra?[extra]:[])]]
    }))})
  }
  return <section className="question">
    <div className="spread"><div className="row eyebrow"><MessageCircleQuestion/>{q.header||'等你回答'}{q.multi?' · 多选':''}</div><span className="tiny faint">{step+1} / {qs.length}</span></div>
    <h3>{q.question}</h3>
    <Choices q={q} selected={selected} select={label=>{
      const updated=selected.includes(label)?selected.filter(x=>x!==label):q.multi?[...selected,label]:[label]
      setChoices({...choices,[q.id]:updated})
    }}/>
    <textarea rows={1} aria-label="输入回答" className="field" placeholder={placeholder} value={note} onChange={e=>setNotes({...notes,[q.id]:e.target.value})}/>
    <div className="cta">{step>0&&<button className="secondary" onClick={()=>setStep(step-1)}>上一步</button>}
      <button className="primary" disabled={disabled||(!selected.length&&!note.trim())} onClick={submit}>
        {step<qs.length-1?<>下一步 <ArrowRight/></>:'提交回答'}
      </button>
    </div>
  </section>
}

function CodeBlock({text,language}:{text:string,language:string}) {
  const [label,setLabel]=useState('复制')
  return <div className="code">
    <div className="spread"><span className="muted">{language}</span>
      <button className="link" onClick={async()=>{
        try {await navigator.clipboard.writeText(text); setLabel('已复制')}
        catch { setLabel('请长按复制') }
        setTimeout(()=>setLabel('复制'),2000)
      }}><Copy/>{label}</button></div>
    <pre>{text}</pre>
  </div>
}

function ImageItem({src,alt}:{src?:string,alt:string}) {
  const [open,setOpen]=useState(false)
  if(!src||!/^data:image\/(jpeg|jpg|png|gif|webp);base64,/i.test(src))return <span>{alt||'请在 Mac 上查看图片'}</span>
  return <>
    <button className="imageBtn" onClick={()=>setOpen(true)}><img src={src} alt={alt||'查看图片'} loading="lazy" /></button>
    {open&&<Sheet title={alt||'查看图片'} close={()=>setOpen(false)}><img className="fullImage" src={src} alt={alt}/></Sheet>}
  </>
}

export const Message=memo(function Message({item}:{item:Item}){
  if(item.kind==='user')return <div className="bubble">{item.text}</div>
  if(item.kind==='error')return <Problem message={item.text||item.title||'执行失败'}/>
  if(item.kind==='image')return <ImageItem src={item.src} alt={item.title||item.text} />
  if(item.kind==='activity')return <details className="operation">
    <summary><span className="row"><Terminal/><span className="txt">{item.title||item.text||'执行记录'}</span></span></summary>
    {(item.detail||item.text)&&<pre className="code">{item.detail||item.text}</pre>}
  </details>
  return <div className="response">
    <Markdown remarkPlugins={[remarkGfm]} skipHtml urlTransform={s=>/^https?:\/\//i.test(s)||/^data:image\/(jpeg|jpg|png|webp|gif);base64,/i.test(s)?s:''} components={{
      a:({href,children})=>href&&/^https?:\/\//i.test(href)?<a href={href} target="_blank" rel="noreferrer noopener">{children}</a>:<span>{children}</span>,
      img:({src,alt})=><ImageItem src={typeof src==='string'?src:undefined} alt={alt||''}/>,
      pre:({node,children})=>{
        const code=node?.children[0]
        if(code?.type!=='element'||code.children[0]?.type!=='text') return <pre>{children}</pre>
        return <CodeBlock text={code.children[0].value} language={String(code.properties.className||'').replace(/^language-/,'')} />
      },
      table:({children})=><div className="tableScroll"><table>{children}</table></div>
    }}>{item.text}</Markdown>
  </div>
},(a,b)=>a.item.kind===b.item.kind && a.item.text===b.item.text && a.item.title===b.item.title && a.item.detail===b.item.detail && a.item.src===b.item.src)
