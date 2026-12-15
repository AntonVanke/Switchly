import {useEffect,useId,useRef,useState,type PointerEvent} from 'react'
import {ChevronLeft,ChevronRight,Info} from 'lucide-react'
import {AccountOverview,UsagePage} from './Accounts'
import {client} from './transport'
import {IconButton,Problem,Segments,Sheet,errorText} from './ui'
import type {Accounts,Thread,useQuery} from './data'
import {SessionUsage} from './SessionUsage'
import {Digits,Tokens} from './Numbers'
import './dashboard.css'

type Totals={tokens:number,milliseconds:number,segments:number}
type Model={
  id:string,source:'reported'|'rerouted'|'selected'|'unknown',lastAt:number,latest?:number,sampleCount?:number,estimating?:boolean,
  day:Totals,history:Totals,recent:Totals,baseline?:number,slower:boolean,hours:Totals[]
}
type Report={revision:string,indexing:boolean,labels:string[],hourStart:number,models:Model[],generated?:Model[]}
const sources={reported:'服务端返回',rerouted:'服务端重定向',selected:'会话所选模型',unknown:'未记录模型'}
const rate=(t:Totals)=>t.milliseconds&&t.tokens?t.tokens*1000/t.milliseconds:undefined
const fixed=(n?:number)=>n===undefined?'-':n.toFixed(1)
const withUnit=(n?:number)=>n===undefined?'-':fixed(n)+' Token/s'
const name=(id:string)=>id==='unknown'?'未知模型':id.replace(/^gpt-/i,'GPT-').replace(/^(GPT-\d+(?:\.\d+)?)-(\w)/,(_,m,c)=>m+' '+c.toUpperCase())
function difference(value?:number,base?:number){
  if(value===undefined||!base)return '-'
  const d=100*(value/base-1)
  return Math.abs(d)<0.05?'0.0%':(d>0?'+':'')+fixed(d)+'%'
}
function since(at:number,now:number){
  const elapsed=(now-at)/1000
  if(elapsed<2)return '刚刚'
  if(elapsed<60)return Math.floor(elapsed)+' 秒前'
  if(elapsed<3600)return Math.floor(elapsed/60)+' 分钟前'
  if(elapsed<86400)return Math.floor(elapsed/3600)+' 小时前'
  return Math.floor(elapsed/86400)+' 天前'
}

function useSpeed(online:boolean){
  const [report,setReport]=useState<Report>()
  const [error,setError]=useState('')
  const [refresh,retry]=useState(0)
  const latest=useRef<Report|undefined>(undefined)
  useEffect(()=>{
    if(!online)return
    let stopped=false,reading=false,timer:number
    const poll=async()=>{
      clearTimeout(timer)
      if(stopped||document.hidden||reading)return
      reading=true
      let delay=850
      try{
        const reply:Report|{unchanged:true}=await client.request('speed',{revision:latest.current?.revision})
        if(stopped)return
        if(!('unchanged' in reply)){
          if(!Array.isArray(reply.models)||reply.labels?.length!==24)throw Error('请更新 Mac 上的 Switchly')
          latest.current=reply
          setReport(reply)
        }
        const report=latest.current
        if(report?.indexing)delay=240
        else if(report?.models[0]?.estimating||Date.now()-Math.max(report?.models[0]?.lastAt??0,report?.generated?.[0]?.lastAt??0)<10000)delay=400
        setError('')
      }catch(err){
        if(!stopped){
          const reason=errorText(err)
          setError(reason==='不支持此操作'?'请将 Mac 上的 Switchly 更新至 v0.25.0 或更高版本':reason)
        }
        delay=15000
      }finally{
        reading=false
        if(!stopped&&!document.hidden)timer=window.setTimeout(poll,delay)
      }
    }
    void poll()
    document.addEventListener('visibilitychange',poll)
    return ()=>{stopped=true;clearTimeout(timer);document.removeEventListener('visibilitychange',poll)}
  },[online,refresh])
  return {report,error,reload:()=>retry(n=>n+1)}
}

function Plot({model:m,labels,index,select}:{model:Model,labels?:string[],index?:number,select?:(i:number)=>void}){
  const id=useId()
  const full=!!labels
  const values=m.hours.map(rate)
  const samples=values.filter(v=>v!==undefined)
  const height=full?172:24,width=full?322:66,start=full?31:2,end=width-(full?9:2)
  const bottom=height-(full?24:3),top=full?10:3
  const low=full||!samples.length?0:Math.min(...samples)*.96
  const max=Math.max(1,...samples,full?m.baseline||0:0)
  const high=full?Math.ceil(max*1.08/20)*20:max
  const x=(i:number)=>start+(end-start)*i/23
  const y=(n:number)=>bottom-(n-low)/(high-low)*(bottom-top)
  const runs:number[][]=[]
  values.forEach((v,i)=>{
    if(v===undefined)return
    if(values[i-1]===undefined)runs.push([])
    runs[runs.length-1].push(i)
  })
  const scrub=(e:PointerEvent<SVGSVGElement>)=>{
    if(!select)return
    const rect=e.currentTarget.getBoundingClientRect()
    const pos=(e.clientX-rect.left)*width/rect.width
    select(Math.max(0,Math.min(23,Math.round(23*(pos-start)/(end-start)))))
  }
  const point=index===undefined?undefined:values[index]
  return <svg className={full?'speedChart':'spark'} viewBox={'0 0 '+width+' '+height} aria-hidden={!full}
    role={full?'slider':undefined} aria-label={full?'每小时平均生成速度':undefined} tabIndex={full?0:undefined}
    aria-valuemin={full?0:undefined} aria-valuemax={full?23:undefined} aria-valuenow={index}
    aria-valuetext={index!==undefined?labels?.[index]+' '+withUnit(point):undefined}
    onPointerDown={e=>{if(full){e.currentTarget.setPointerCapture(e.pointerId);scrub(e)}}}
    onPointerMove={e=>{if(e.currentTarget.hasPointerCapture(e.pointerId))scrub(e)}}
    onKeyDown={e=>{
      if(index===undefined||!select)return
      if(['ArrowLeft','ArrowRight','Home','End'].includes(e.key)){
        e.preventDefault()
        select(e.key==='Home'?0:e.key==='End'?23:Math.min(23,Math.max(0,index+(e.key==='ArrowLeft'?-1:1))))
      }
    }}>
    {full&&<>
      <defs><linearGradient id={id} x1="0" x2="0" y1="0" y2="1"><stop stopColor="var(--teal)" stopOpacity=".2"/><stop offset="1" stopColor="var(--teal)" stopOpacity="0"/></linearGradient></defs>
      {[0,1,2,3,4].map(i=><g key={i}>
        <line x1={start} x2={end} y1={y(i*high/4)} y2={y(i*high/4)} stroke="var(--line)"/>
        <text x={start-7} y={y(i*high/4)+3.5} textAnchor="end">{i*high/4}</text>
      </g>)}
      {[0,6,12,18,23].map(i=><text key={i} x={x(i)} y={bottom+19} textAnchor={i===0?'start':i===23?'end':'middle'}>{labels[i]}</text>)}
      {m.baseline!==undefined&&<line x1={start} x2={end} y1={y(m.baseline)} y2={y(m.baseline)} stroke="var(--mid)" strokeDasharray="4 4"/>}
      {index!==undefined&&<line x1={x(index)} x2={x(index)} y1={top} y2={bottom} stroke="var(--dim)" opacity=".4"/>}
    </>}
    {runs.map(run=>{
      const first=run[0],last=run[run.length-1]
      if(first===last)return <circle key={first} cx={x(first)} cy={y(values[first]!)} r={full?2.8:1.7} fill="var(--teal)"/>
      const path='M'+run.map(i=>x(i)+' '+y(values[i]!)).join(' L')
      return <g key={first}>
        {full&&<path d={path+' V'+bottom+' H'+x(first)+' Z'} fill={'url(#'+id+')'}/>}
        <path d={path} stroke="var(--teal)" strokeWidth={full?2.25:1.7} fill="none" strokeLinejoin="round" strokeLinecap="round"/>
      </g>
    })}
    {point!==undefined&&index!==undefined&&<circle cx={x(index)} cy={y(point)} r={4.7} fill="var(--jade)" stroke="var(--paper)" strokeWidth={2}/>}
  </svg>
}

function SpeedDigits({value,animate}:{value?:number,animate:boolean}){
  const text=fixed(value)
  return <strong aria-label={text}>{Array.from(text,(char,i)=>
    <span key={String(text.length-i)+char} className={animate&&char!=='.'?'speedDigit':''} aria-hidden="true">{char}</span>)}</strong>
}

function Speed({online}:{online:boolean}){
  const {report,error,reload}=useSpeed(online)
  const [chosen,setChosen]=useState<string>()
  const [output,setOutput]=useState<boolean>()
  const [stamp,setStamp]=useState<number>()
  const [info,setInfo]=useState(false)
  const [now,setNow]=useState(Date.now)
  useEffect(()=>{
    let id:number
    const tick=()=>{
      clearInterval(id)
      if(document.hidden)return
      setNow(Date.now())
      id=window.setInterval(()=>setNow(Date.now()),1000)
    }
    tick()
    document.addEventListener('visibilitychange',tick)
    return ()=>{clearInterval(id);document.removeEventListener('visibilitychange',tick)}
  },[])
  const showOutput=!!report?.generated?.length&&(!report.models.length||
    (output??(report.generated[0].lastAt>=report.models[0].lastAt)))
  const rows=(showOutput?report?.generated:report?.models)??[]
  const m=rows.find(v=>v.id===chosen)??rows[0]
  if(!m||!report)return <div className="scroll pad">
    {error?<Problem message={error} retry={reload}/>:<p className="speedEmpty muted">{!online?'等待 Mac 上线':!report||report.indexing?'正在统计生成速度…':'暂无生成速度'}</p>}
  </div>
  const index=stamp===undefined?23:Math.max(0,Math.min(23,Math.floor((stamp-report.hourStart)/3600)))
  const select=(i:number)=>setStamp(i===23?undefined:report.hourStart+i*3600)
  const hour=m.hours[index],value=rate(hour)
  const time=report.labels[index]
  const age=Date.now()-m.lastAt
  const pulse=online&&m.latest!==undefined&&age>=-1000&&age<8000&&!error
  const slow=value!==undefined&&!!m.baseline&&value<m.baseline*.8
  return <div className="scroll speed">
    {error&&<Problem message={error} retry={reload}/>}
    <section className="speedMain">
      {!!report.generated?.length&&!!report.models.length&&<Segments options={['模型输出','回复正文']}
        current={showOutput?0:1} select={i=>setOutput(i===0)}/>}
      <div className="spread muted tiny"><span className="row"><i key={m.lastAt} className={'sampleDot'+(online&&age<900000?' fresh':'')+(pulse?' pulse':'')}/>{m.estimating?(online&&age<2500?'正文流速 · 估算':'上次估算 · '+since(m.lastAt,now)):
          ((m.sampleCount??1)>1?'近 '+m.sampleCount+' 段':'最近一段')+' · '+since(m.lastAt,now)}</span>
        {report.indexing&&<span>统计中…</span>}<IconButton icon={Info} label="统计口径" kind="plain" onClick={()=>setInfo(true)}/></div>
      <div className="speedNow"><SpeedDigits value={m.latest} animate={pulse}/><span className="muted">Token/s</span>{m.slower&&online&&<b className="slowTag">近期偏慢</b>}</div>
      <div className="spread"><strong className="txt" title={m.id}>{name(m.id)}</strong><span className="tiny muted">{sources[m.source]}</span></div>
      <div className="speedMetrics">
        <div>24 小时均速<b><Digits value={fixed(rate(m.day))}/></b></div><div>7 天基线<b><Digits value={fixed(m.baseline)}/></b></div><div>较基线<b><Digits value={difference(m.estimating?undefined:m.latest,m.baseline)}/></b></div>
      </div>
      <div className="spread speedTitle"><h2>模型速度</h2><span>Token/s · 较基线</span></div>
      {rows.map(row=><button className="speedModel" key={row.id} aria-pressed={row.id===m.id}
        onClick={()=>{setChosen(row.id);setStamp(undefined)}}>
        <span className="txt" title={row.id}><b>{name(row.id)}</b><small>{since(row.lastAt,now)}</small></span>
        <Plot model={row}/><b key={fixed(row.latest)} className={online&&Date.now()-row.lastAt<8000?'speedDigit':''}>{fixed(row.latest)}</b><b className={row.slower?'speedSlow':''}><Digits value={difference(row.estimating?undefined:row.latest,row.baseline)}/></b>
      </button>)}
    </section>
    <section className="speedTrend">
      <div className="spread speedTitle"><h2>每小时平均生成速度</h2><span>近 24 小时</span></div>
      <div className="row tiny muted speedLegend"><i/><span className="txt">{name(m.id)}</span><i/>7 天基线</div>
      <Plot model={m} labels={report.labels} index={index} select={select}/>
      <div className="row speedRange"><span className="tiny muted grow">Token/s</span>
        <IconButton icon={ChevronLeft} label="上一小时" disabled={!index} onClick={()=>select(index-1)}/>
        <b>{time}–{time.slice(0,2)}:59</b>
        <IconButton icon={ChevronRight} label="下一小时" disabled={index===23} onClick={()=>select(index+1)}/>
      </div>
      <div className="line spread">时段均速<b><Digits value={withUnit(value)}/></b></div>
      <div className="line spread">较 7 天基线<b className={slow?'speedSlow':''}><Digits value={difference(value,m.baseline)}/></b></div>
      <div className="line spread">输出 Token<b><Tokens n={hour.milliseconds?hour.tokens:undefined}/></b></div>
      <div className="line spread">生成用时<b><Digits value={hour.milliseconds?fixed(hour.milliseconds/1000)+' 秒':'-'}/></b></div>
      <div className="line spread">近 15 分钟均速<b className={m.slower?'speedSlow':''}><Digits value={withUnit(rate(m.recent))}/></b></div>
    </section>
    {info&&<Sheet title="统计口径" close={()=>setInfo(false)}>
      <div className="speedInfo"><p>「模型输出」含推理、工具调用参数和正文。「回复正文」只计可见文本。流式估算不计入历史。</p><p>用实际 Token 数除以生成用时，排除工具执行和等待。仅统计至少 0.5 秒的有效片段，连续短片段按用时加权。</p>
      <p>基线取图表前 7 天，至少 5 段、200 Token。近 15 分钟至少 3 段、100 Token，且均速比基线低 20% 以上时标记偏慢。</p>
      <p>时段按 Mac 的本地时间显示。</p></div>
    </Sheet>}
  </div>
}

function OverviewSpeed({online,show}:{online:boolean,show:()=>void}){
  const {report,error}=useSpeed(online)
  const generated=report?.generated?.[0],body=report?.models[0]
  const latest=generated&&generated.lastAt>=(body?.lastAt??0)?generated:body
  const [,expire]=useState(0)
  const stamp=latest?.lastAt
  useEffect(()=>{
    if(!stamp)return
    const delay=stamp+12000-Date.now()
    if(delay<=0)return
    const timer=window.setTimeout(()=>expire(n=>n+1),delay+1)
    return ()=>clearTimeout(timer)
  },[stamp])
  const age=Date.now()-(stamp??0)
  const rate=online&&!error&&age>=-1000&&age<12000?latest?.latest:undefined
  return <button className="ovSpeed" onClick={show}>
    <span className="tiny muted row">实时速率<ChevronRight/></span>
    <div>{rate!==undefined&&latest?.estimating&&'≈'}<SpeedDigits value={rate} animate={rate!==undefined}/><span className="muted"> t/s</span></div>
  </button>
}

export function Dashboard({users,online,connection,initial,threads}:{users:ReturnType<typeof useQuery<Accounts>>,online:boolean,connection:string,initial?:number,threads:Thread[]}){
  const [view,setView]=useState(initial===undefined?0:2)
  const [scope,setScope]=useState(initial)
  return <>
    <div className="heading spread dashHead">
      <div><h1 className="pageTitle">仪表盘</h1>{view===1&&<div className="tiny muted">本机 · 全部账号</div>}</div>
      <Segments options={['概览','速度','用量','会话']} current={view} select={setView}/>
    </div>
    {view===0&&<AccountOverview users={users} online={online} threads={threads} speed={<OverviewSpeed online={online} show={()=>setView(1)}/>}/>}
    {view===1&&<Speed online={online}/>}
    {view===2&&<UsagePage users={users} online={online} scope={scope} setScope={setScope}/>}
    {view===3&&<SessionUsage online={online} connection={connection} supported={users.value&&!!users.value.sessionUsage}/>}
  </>
}
