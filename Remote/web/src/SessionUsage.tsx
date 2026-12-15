import {useMemo,useState} from 'react'
import {ArrowDownWideNarrow,ChevronDown,ChevronLeft,ChevronRight,Folder,Info,ChevronsLeftRight,ChevronsRightLeft,Monitor,ChartNoAxesColumn} from 'lucide-react'
import {useUsageReport} from './useUsageReport'
import {IconButton,Problem,Segments,Row,Sheet} from './ui'
import {Digits,Tokens} from './Numbers'
import {tokenCount} from './usageNumbers'
import {type Turn,type Report,type Entry,mergeReport,summarize} from './sessionReport'
import './session.css'

const periods=[7,30,90]
const percent=(n:number,total:number)=>{
  const ratio=n/total
  return ratio>0&&ratio<.0005?'<0.1%':ratio<1&&ratio>.9995?'>99.9%':+(100*ratio).toFixed(1)+'%'
}

function Breakdown({turns,tokens,precise,mini=false}:{turns:Turn[],tokens:number,precise:boolean,mini?:boolean}){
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
  const total=values.every(v=>v!==undefined)?values.reduce((a,b)=>a+b,0):0
  const labels=['缓存输入','未缓存输入','输出']
  return <div className={mini?'suSplit mini':'suSplit'}>
    {!mini&&total>0&&<div className="suStack" aria-hidden="true">
      {values.map((v,i)=>{
        const start=values.slice(0,i).reduce<number>((a,b)=>a+(b??0),0)
        return <i key={i} style={{transform:'translateX('+start/total*100+'%) scaleX('+(v??0)/total+')'}}/>
      })}
    </div>}
    {labels.map((label,i)=>{
      const n=values[i]
      return <div className="suLegend" key={label}><span className="row"><i/>{label}</span>
        <b><Tokens n={n} precise={precise}/></b>{!mini&&<span className="muted"><Digits value={n===undefined?'-':percent(n,tokens)}/></span>}
      </div>
    })}
  </div>
}

function TurnLine({turn,index,first,precise}:{turn:Turn,index:number,first:boolean,precise:boolean}){
  const [expanded,show]=useState(first)
  const stamp=new Date(turn.timestamp).toLocaleString('zh-CN',{month:'numeric',day:'numeric',hour:'2-digit',minute:'2-digit',hour12:false})
  return <div className="suTurn">
    <button aria-expanded={expanded} onClick={()=>show(!expanded)}>
      <span className="suOrdinal">{String(index).padStart(2,'0')}</span>
      <span className="txt grow">{turn.title||stamp}</span><b><Tokens n={turn.tokens} precise={precise}/></b><ChevronDown/>
    </button>
    {expanded&&<div className="suTurnInfo">
      {turn.title&&<div className="tiny muted">{stamp}</div>}
      <Breakdown turns={[turn]} tokens={turn.tokens} precise={precise} mini/>
    </div>}
  </div>
}

function Amount({tokens,precise,toggle}:{tokens:number,precise:boolean,toggle:()=>void}){
  const content=<><Tokens n={tokens} precise={precise}/><small>Token</small></>
  if(tokens<1e4)return <div className="suAmount">{content}</div>
  return <button className="suAmount" aria-label={(precise?'精简用量':'显示精确用量')+'，'+tokenCount(tokens,true)+' Token'}
    aria-pressed={precise} onClick={toggle}>{content}{precise?<ChevronsRightLeft/>:<ChevronsLeftRight/>}</button>
}

function Detail({entry,period}:{entry:Entry,period:ReturnType<typeof summarize>}){
  const [precise,setPrecise]=useState(false)
  return <>
    <h2 className="suTopic">{entry.title}</h2>
    <div className="row muted suMeta"><Folder/><span className="txt">{entry.project}</span> · {period.span} · <Digits value={entry.turns.length}/> 轮</div>
    <div className="suTile">
      <div className="spread"><span className="muted">本会话用量</span>
        <span className="suAccent">占所选范围 <Digits value={percent(entry.tokens,period.total)}/></span></div>
      <Amount tokens={entry.tokens} precise={precise} toggle={()=>setPrecise(!precise)}/>
      <Breakdown turns={entry.turns} tokens={entry.tokens} precise={precise}/>
      <div className="spread suMean"><span className="muted">每轮平均用量</span><b><Tokens n={Math.round(entry.tokens/entry.turns.length)} precise={precise}/> Token</b></div>
    </div>
    <div className="spread suListHead"><h2>每轮用量</h2><span className="muted tiny">最近优先</span></div>
    {entry.turns.map((turn,i)=><TurnLine key={turn.id} turn={turn} index={entry.turns.length-i} first={!i} precise={precise}/>)}
  </>
}

function Chart({period}:{period:ReturnType<typeof summarize>}){
  const {bars,total,count,entries}=period
  const [precise,setPrecise]=useState(false)
  const [active,select]=useState(bars.length-1)
  const peak=Math.max(1,...bars.map(b=>b.tokens))
  return <div className="suOverview">
    <div className="spread">
      <div><div className="muted">会话总用量</div><Amount tokens={total} precise={precise} toggle={()=>setPrecise(!precise)}/></div>
      <div className="suNumbers"><div><Digits value={entries.length}/> 个会话 · <Digits value={count}/> 轮</div>
        <div className="suAccent" aria-live="polite">{bars[active].span}　<Tokens n={bars[active].tokens||undefined} precise={precise}/></div></div>
    </div>
    <div className="suBars">
      {bars.map((b,i)=><button key={b.label} aria-pressed={i===active} onClick={()=>select(i)}
        aria-label={b.span+'，'+(b.tokens?tokenCount(b.tokens,true)+' Token':'暂无记录')}>
        <i style={{transform:'scaleY('+(b.tokens?Math.max(3/82,b.tokens/peak):1/82)+')'}}/>{b.label}
      </button>)}
    </div>
  </div>
}

export function SessionUsageContent({report,thread}:{report:Report,thread?:string}){
  const [range,setRange]=useState(0)
  const [choosing,setChoosing]=useState(false)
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
        <button className="suProject" aria-label="项目" aria-haspopup="dialog" onClick={()=>setChoosing(true)}>
          <span className="txt">{currentProject||'全部项目'}</span><ChevronDown/>
        </button>
      </div>
      {note}
      {entries.length?<><Chart key={range+currentProject} period={period}/>
        <div className="spread suListHead"><h2>会话排行</h2>
          <button className="muted" onClick={()=>setRecent(!recent)}>{recent?'最近活跃':'用量从高到低'}<ArrowDownWideNarrow/></button></div>
        {entries.map((s,i)=><button className="suRank" key={s.id} onClick={()=>select(s.id)} aria-current={entry.id===s.id}>
          <span className="suIndex">{String(i+1).padStart(2,'0')}</span>
          <span className="grow">
            <span className="spread"><span className="txt">{s.title}</span><b><Tokens n={s.tokens}/></b></span>
            <span className="suTrack"><i style={{transform:'scaleX('+Math.max(.006,s.tokens/total)+')'}}/></span>
            <span className="spread muted tiny"><span className="txt">{s.project} · <Digits value={s.turns.length}/> 轮</span><Digits value={percent(s.tokens,total)}/></span>
          </span><ChevronRight/>
        </button>)}
      </>:empty}
    </div>
    {choosing&&<Sheet title="选择项目" close={()=>setChoosing(false)}>
      {['',...projects].map(name=><Row icon={Folder} key={name} title={name||'全部项目'} checked={name===currentProject}
        onClick={()=>{select('');setProject(name);setChoosing(false)}}/>)}
    </Sheet>}
    {entry&&<div className="scroll suDetailPane" key={entry.id}>
      <div className="row suBack"><IconButton icon={ChevronLeft} label="返回会话排行" kind="" onClick={()=>select('')}/>会话用量</div>
      <Detail entry={entry} period={period}/>
    </div>}
  </div>
}

export function SessionUsage({online,thread,supported,connection='正在连接'}:{
  online:boolean,thread?:string,supported?:boolean,connection?:string
}){
  const {value:report,error,run}=useUsageReport<Report>('sessionUsage',online&&supported!==false,mergeReport)
  const cached=supported!==false&&report
  const status=!online?connection:supported===false?'请将 Mac 上的 Switchly 更新到 0.32.0 或更高版本':
    error?'':!cached?'正在统计会话用量…':''
  const hint=status?<p role="status" className="muted suStatus">
    {!cached&&!thread&&(online&&supported!==false?<ChartNoAxesColumn/>:<Monitor/>)}{status}
  </p>:error?<Problem message={error} retry={run}/>:null
  const body=<>{hint}{cached&&<SessionUsageContent report={cached} thread={thread}/>}</>
  return thread?body:<div className={cached?'suPage':'suPage suPending'}>{body}</div>
}
