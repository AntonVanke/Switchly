import {useEffect,useMemo,useRef,useState} from 'react'
import {ArrowDownWideNarrow,ChevronDown,ChevronLeft,ChevronRight,Folder,Info} from 'lucide-react'
import {client} from './transport'
import {errorText,IconButton,Problem,Segments} from './ui'
import './session.css'

type Turn={id:string,title:string,day:string,timestamp:number,tokens:number,input?:number,cached?:number,output?:number}
type Session={id:string,title:string,project:string,turns:Turn[]}
type Report={today:string,partial:boolean,sessions:Session[],revision:string}
type Entry=Session&{tokens:number}
const periods=[7,30,90]
const exact=(n:number)=>n.toLocaleString('zh-CN')
const short=(n:number)=>n<1e4?exact(n):n<1e8?+(n/1e4).toFixed(2)+'万':+(n/1e8).toFixed(2)+'亿'
const percent=(n:number,total:number)=>{
  const ratio=n/total
  return ratio>0&&ratio<.0005?'<0.1%':ratio<1&&ratio>.9995?'>99.9%':+(100*ratio).toFixed(1)+'%'
}
const dayLabel=(day:string)=>Number(day.slice(5,7))+'/'+Number(day.slice(8))

// Keep the Mac's calendar days even if the phone is in another time zone.
export function summarize(report:Report,days:number,project:string,recent:boolean){
  const end=Date.parse(report.today+'T00:00:00Z')
  const dates=Array.from({length:days},(_,i)=>new Date(end-(days-1-i)*86400000).toISOString().slice(0,10))
  const step=days===7?1:days===30?5:15
  const buckets=new Map(dates.map((day,i)=>[day,Math.floor(i/step)]))
  const bars=Array.from({length:days/step},(_,i)=>{
    const label=dayLabel(dates[i*step]),last=dayLabel(dates[(i+1)*step-1])
    return {label,span:step===1?label:label+' – '+last,tokens:0}
  })
  let total=0,count=0
  const entries:Entry[]=[]
  const projects=new Set<string>()
  for(const session of report.sessions){
    projects.add(session.project)
    if(project&&session.project!==project)continue
    const merged=new Map<string,Turn>()
    let tokens=0
    for(const t of session.turns){
      const bucket=buckets.get(t.day)
      if(bucket===undefined)continue
      bars[bucket].tokens+=t.tokens
      tokens+=t.tokens
      const row=merged.get(t.id)
      if(!row){merged.set(t.id,{...t});continue}
      row.tokens+=t.tokens
      for(const key of ['input','cached','output'] as const){
        const a=row[key],b=t[key]
        row[key]=a===undefined||b===undefined?undefined:a+b
      }
    }
    if(!merged.size)continue
    const turns=[...merged.values()]
    count+=turns.length
    total+=tokens
    entries.push({...session,turns,tokens})
  }
  entries.sort((a,b)=>(recent?0:b.tokens-a.tokens)||b.turns[0].timestamp-a.turns[0].timestamp||a.id.localeCompare(b.id))
  return {entries,projects:[...projects].sort(),total,count,bars,span:dayLabel(dates[0])+' – '+dayLabel(report.today)}
}

function Breakdown({turns,tokens,mini=false}:{turns:Turn[],tokens:number,mini?:boolean}){
  const sum=(read:(turn:Turn)=>number|undefined)=>{
    let amount=0
    for(const turn of turns){
      const n=read(turn)
      if(n===undefined)return
      amount+=n
    }
    return amount
  }
  const values=[sum(t=>t.cached),sum(t=>t.input===undefined||t.cached===undefined?undefined:t.input-t.cached),sum(t=>t.output)]
  const labels=['缓存输入','未缓存输入','输出']
  return <div className={mini?'suSplit mini':'suSplit'}>
    {!mini&&values.every(v=>v!==undefined)&&<div className="suStack" aria-hidden="true">
      {values.map((v,i)=><i key={i} style={{flex:v}}/>)}
    </div>}
    {labels.map((label,i)=>{
      const n=values[i]
      return <div className="suLegend" key={label}><span className="row"><i/>{label}</span>
        <b>{n===undefined?'-':exact(n)}</b>{!mini&&<span className="muted">{n===undefined?'-':percent(n,tokens)}</span>}
      </div>
    })}
  </div>
}

function TurnLine({turn,index,first}:{turn:Turn,index:number,first:boolean}){
  const [expanded,show]=useState(first)
  const stamp=new Date(turn.timestamp).toLocaleString('zh-CN',{month:'numeric',day:'numeric',hour:'2-digit',minute:'2-digit',hour12:false})
  return <div className="suTurn">
    <button aria-expanded={expanded} onClick={()=>show(!expanded)}>
      <span className="suOrdinal">{String(index).padStart(2,'0')}</span>
      <span className="txt grow">{turn.title||stamp}</span><b>{exact(turn.tokens)}</b><ChevronDown/>
    </button>
    {expanded&&<div className="suTurnInfo">
      {turn.title&&<div className="tiny muted">{stamp}</div>}
      <Breakdown turns={[turn]} tokens={turn.tokens} mini/>
    </div>}
  </div>
}

function Detail({entry,period}:{entry:Entry,period:ReturnType<typeof summarize>}){
  return <>
    <h2 className="suTopic">{entry.title}</h2>
    <div className="row muted suMeta"><Folder/><span className="txt">{entry.project}</span> · {period.span} · {entry.turns.length} 轮</div>
    <div className="suTile">
      <div className="spread"><span className="muted">本会话用量</span>
        <span className="suAccent">占所选范围 {percent(entry.tokens,period.total)}</span></div>
      <div className="suAmount">{exact(entry.tokens)}<small>Token</small></div>
      <Breakdown turns={entry.turns} tokens={entry.tokens}/>
      <div className="spread suMean"><span className="muted">每轮平均用量</span><b>{exact(Math.round(entry.tokens/entry.turns.length))} Token</b></div>
    </div>
    <div className="spread suListHead"><h2>每轮用量</h2><span className="muted tiny">最近优先</span></div>
    {entry.turns.map((turn,i)=><TurnLine key={turn.id} turn={turn} index={entry.turns.length-i} first={!i}/>)}
  </>
}

function Chart({period}:{period:ReturnType<typeof summarize>}){
  const {bars,total,count,entries}=period
  const [active,select]=useState(bars.length-1)
  const peak=Math.max(1,...bars.map(b=>b.tokens))
  return <div className="suOverview">
    <div className="spread">
      <div><div className="muted">会话总用量</div><div className="suAmount" title={exact(total)+' Token'}>{short(total)}<small>Token</small></div></div>
      <div className="suNumbers"><div>{entries.length} 个会话 · {count} 轮</div>
        <div className="suAccent" aria-live="polite">{bars[active].span}　{bars[active].tokens?short(bars[active].tokens):'-'}</div></div>
    </div>
    <div className="suBars">
      {bars.map((b,i)=><button key={b.label} aria-pressed={i===active} onClick={()=>select(i)}
        aria-label={b.span+'，'+(b.tokens?exact(b.tokens)+' Token':'暂无记录')}>
        <i style={{height:b.tokens?Math.max(3,b.tokens/peak*82):1}}/>{b.label}
      </button>)}
    </div>
  </div>
}

export function SessionUsageContent({report,thread}:{report:Report,thread?:string}){
  const [range,setRange]=useState(0)
  const [project,setProject]=useState('')
  const [recent,setRecent]=useState(false)
  const [selected,select]=useState('')
  const currentProject=report.sessions.some(s=>s.project===project)?project:''
  const period=useMemo(()=>summarize(report,periods[range],currentProject,recent),[report,range,currentProject,recent])
  const {projects,entries,total}=period
  const chosen=entries.find(s=>s.id===(thread||selected))
  const entry=chosen||entries[0]
  const ranges=<Segments options={periods.map(n=>'近 '+n+' 天')} current={range} select={i=>{select('');setRange(i)}}/>
  const note=report.partial&&<div className="row muted tiny suNote"><Info/>部分历史缺失，仅统计可核对的用量</div>
  const empty=<p className="muted suEmpty">所选时间内暂无会话用量</p>
  if(thread)return <div className="suSheet">
    {ranges}{note}{chosen?<Detail entry={chosen} period={period}/>:empty}
  </div>
  return <div className={'suLayout'+(chosen?' showDetail':'')}>
    <div className="scroll suOverviewPane">
      <div className="spread suFilter">{ranges}
        <label className="row"><span className="txt">{currentProject||'全部项目'}</span><ChevronDown/>
          <select aria-label="项目" value={currentProject} onChange={e=>{select('');setProject(e.target.value)}}>
            <option value="">全部项目</option>
            {projects.map(name=><option key={name}>{name}</option>)}
          </select>
        </label>
      </div>
      {note}
      {entries.length?<><Chart key={range+currentProject} period={period}/>
        <div className="spread suListHead"><h2>会话排行</h2>
          <button className="muted" onClick={()=>setRecent(!recent)}>{recent?'最近活跃':'用量从高到低'}<ArrowDownWideNarrow/></button></div>
        {entries.map((s,i)=><button className="suRank" key={s.id} onClick={()=>select(s.id)} aria-current={entry.id===s.id}>
          <span className="suIndex">{String(i+1).padStart(2,'0')}</span>
          <span className="grow">
            <span className="spread"><span className="txt">{s.title}</span><b>{short(s.tokens)}</b></span>
            <span className="suTrack"><i style={{width:100*s.tokens/total+'%'}}/></span>
            <span className="spread muted tiny"><span className="txt">{s.project} · {s.turns.length} 轮</span>{percent(s.tokens,total)}</span>
          </span><ChevronRight/>
        </button>)}
      </>:empty}
    </div>
    {entry&&<div className="scroll suDetailPane" key={entry.id}>
      <div className="row suBack"><IconButton icon={ChevronLeft} label="返回会话排行" kind="" onClick={()=>select('')}/>会话用量</div>
      <Detail entry={entry} period={period}/>
    </div>}
  </div>
}

export function SessionUsage({online,thread,supported}:{online:boolean,thread?:string,supported?:boolean}){
  const [report,setReport]=useState<Report>()
  const revision=useRef<string>(undefined)
  const [error,setError]=useState('')
  const [attempt,retry]=useState(0)
  useEffect(()=>{
    if(!online||supported===false)return
    let disposed=false,busy=false,timer:number
    const update=async()=>{
      if(disposed||busy||document.hidden)return
      clearTimeout(timer)
      busy=true
      try{
        const reply:Report|{unchanged:true}=await client.request('sessionUsage',{revision:revision.current})
        if(disposed)return
        if(!('unchanged' in reply)){revision.current=reply.revision;setReport(reply)}
        setError('')
        timer=window.setTimeout(update,8000)
      }catch(e){if(!disposed)setError(errorText(e))}
      finally{busy=false}
    }
    void update()
    document.addEventListener('visibilitychange',update)
    return ()=>{disposed=true;clearTimeout(timer);document.removeEventListener('visibilitychange',update)}
  },[online,supported,attempt])
  if(supported===false)return <p className="muted suEmpty">请将 Mac 上的 Switchly 更新到 0.32.0 或更高版本</p>
  return <>
    {!online?<p className="muted suOffline">等待 Mac 上线</p>:error?<Problem message={error} retry={()=>{setError('');retry(attempt+1)}}/>:
      !report&&<p className="muted suEmpty">正在统计会话用量…</p>}
    {report&&<SessionUsageContent report={report} thread={thread}/>}
  </>
}
