import {useEffect,useState,type ReactNode} from 'react'
import {Check,ChevronDown,ChevronRight, RefreshCw, User, Users} from 'lucide-react'
import {type Accounts, type Account, type Usage, type Unit, useQuery} from './data'
import {IconButton, Problem, Row, Segments, Sheet} from './ui'

type UserData=ReturnType<typeof useQuery<Accounts>>
const units:Unit[]=['5h','7d','month']
const labels=['5 小时','7 天','月额度']
const date=(n:number,full=false)=>{
  const d=new Date(n*1000)
  return (d.getMonth()+1)+'/'+d.getDate()+(full?' '+d.toLocaleTimeString('zh-CN',{hour:'2-digit',minute:'2-digit',hour12:false}):'')
}
const tone=(n:number)=>n<=0?'var(--dim)':n<15?'var(--amber)':'var(--teal)'

export function Avatar({a}:{a:Account}){
  const colors=['#008a75','#3477d9','#9a5d31','#7651b7','#207e68','#637891']
  return <span className="avatar" style={{background:colors[Math.abs(a.id)%colors.length]}}>{a.name.slice(0,2).toUpperCase()}</span>
}
function Track({n}:{n:number}){
  return <div className="track"><div style={{width:Math.min(100,Math.max(0,n))+'%',background:tone(n)}}/></div>
}
export function AccountPage({users,online,wide,showStats}:{users:UserData,online:boolean,wide:boolean,showStats:(id:number)=>void}){
  const [unit,setUnit]=useState(1)
  const [picked,setPicked]=useState<number>()
  const accounts=users.value?.accounts??[]
  const loggedIn=accounts.some(a=>a.current)
  const account=accounts.find(a=>a.id===picked)??(wide?(accounts.find(a=>a.current)??accounts[0]):undefined)
  const enabled=users.value?.accountActions===true
  const allowed=online&&enabled&&!users.busy&&!users.value?.busy
  const progress=users.value?.progress||(users.value?.refreshing?'正在刷新额度…':'')
  const change=(mode:'now'|'wait'|'resume')=>{
    if(allowed&&account?.authorized&&!account.current)void users.run('switch',{account:account.id,mode})
  }
  const close=()=>setPicked(undefined)
  const details=account&&<>
      <div className="row accountHeading"><Avatar a={account}/><div className="grow"><b>{account.name}</b>
        <div className="subtitle">{account.plan}{account.expiresAt?' · '+date(account.expiresAt)+' 到期':''}</div></div></div>
      <div className="block">{units.map((id,j)=>{
        const q=account.quotas[id]
        return <div key={id}>
          <div className="spread line"><span>{labels[j]}</span><div className="grow"><Track n={q?.remaining??0}/></div><b>{q?.remaining===undefined?'-':q.remaining+'%'}</b></div>
          {q?.resetAt&&<div className="tiny muted">{date(q.resetAt,true)} 重置</div>}
        </div>
      })}</div>
      {!wide&&users.error&&<Problem message={users.error}/>}
      {!wide&&progress&&<div className="line plus" role="status">{progress}</div>}
      {!wide&&!progress&&users.value?.notice&&<div className="details" role="status">{users.value.notice}</div>}
      {!account.current&&enabled&&(!account.authorized?
        <div className="details">请在 Mac 上授权此账号</div>:<>
        <div className="details">切换会重开 ChatGPT，Mac 输入框中未发送的内容可能丢失。</div>
        <div className="stack">
          {loggedIn&&<>
            <button disabled={!allowed||!users.value?.resumeEnabled} className="primary" onClick={()=>change('resume')}>切换并继续任务</button>
            {!users.value?.resumeEnabled&&<span className="tiny muted">请先在 Mac 设置中开启「切换后继续正在执行的本地对话」</span>}
            <button disabled={!allowed} className="secondary" onClick={()=>change('wait')}>任务结束后切换</button>
          </>}
          <button disabled={!allowed} className={loggedIn?'secondary':'primary'} onClick={()=>change('now')}>仅切换账号</button>
        </div>
      </>)}
      <div className="cta"><button className={wide?'secondary':'link'} onClick={()=>showStats(account.id)}>查看用量</button></div>
    </>
  return <>
    <div className="heading spread"><h1 className="pageTitle">账号</h1>
      <IconButton label="刷新额度" icon={RefreshCw} disabled={!allowed||users.value?.refreshing} onClick={()=>void users.run('refresh')}/></div>
    <div className="accountLayout">
    <section className="base accountList">
    <Segments inset options={labels} current={unit} select={setUnit}/>
    <div className="scroll pad">
      {users.error&&<Problem message={users.error} retry={()=>void users.run()}/>}
      {online&&users.value&&!enabled&&<div className="details">请将 Mac 上的 Switchly 更新至 0.30.1 或更高版本，以刷新额度和切换账号。</div>}
      {progress&&<div role="status" className="line plus">{progress}</div>}
      {!progress&&users.value?.notice&&<div className="details" role="status">{users.value.notice}</div>}
      {users.value&&!users.value.accounts.length&&<div className="empty">请在 Mac 上添加账号</div>}
      {users.value?.accounts.map(a=>{
        const q=a.quotas[units[unit]]
        const remaining=q?.remaining
        const exp=a.expiresAt && a.expiresAt*1000-Date.now()
        return <button className="acrow" key={a.id} aria-current={wide&&account?.id===a.id||undefined}
          onClick={()=>{setPicked(a.id)}}>
          <Avatar a={a}/><div className="grow"><div className="spread"><strong className="txt">{a.name}</strong>
            <strong style={{color:tone(remaining??0)}}>{remaining===undefined?'-':remaining+'%'}</strong></div>
            <div className="barSpace"><Track n={remaining??0}/></div>
            <div className="spread tiny muted"><span className="txt">
              {a.current?<b className="plus">当前登录</b>:a.recommended?<b className="plus">推荐</b>:a.plan}
              {exp!==undefined && exp<3*86400000&&<b className="expiring">{exp<0?' 已到期':' 即将到期'}</b>}
            </span><span>{q?.resetAt&&date(q.resetAt,true)+' 重置'}</span></div>
          </div><span className="tiny faint"><ChevronRight/></span>
        </button>
      })}
    </div>
    </section>
      {wide&&account&&<section key={account.id} className="scroll accountDetail" aria-label="账号详情">
        <h2 className="sub">{account.current?'当前账号':enabled?'切换账号':'账号详情'}</h2>
        {details}
      </section>}
    </div>
    {!wide&&account&&<Sheet title={account.current?'当前账号':enabled?'切换账号':'账号详情'} close={close}>{details}</Sheet>}
  </>
}

const amount=(n:number|undefined):ReactNode=>n===undefined?'-':n>=1e8?+(n/1e8).toFixed(2)+' 亿':n>=1e4?+(n/1e4).toFixed(2)+' 万':n.toLocaleString('zh-CN')
const sum=(nums:(number|undefined)[])=>nums.some(n=>n!==undefined)?nums.reduce<number>((a,n)=>a+(n||0),0):undefined
function datesAgo(days:number){
  const d=new Date()
  d.setDate(d.getDate()-days)
  return [d.getFullYear(), String(d.getMonth()+1).padStart(2,'0'),String(d.getDate()).padStart(2,'0')].join('-')
}
function monthDay(s:string){return Number(s.slice(5,7))+'/'+Number(s.slice(8))}
export function UsagePage({users,online,scope,setScope}:{users:UserData,online:boolean,scope?:number,setScope:(id?:number)=>void}){
  const [range,setRange]=useState(0)
  const [index,setIndex]=useState(6)
  const [choosing,setChoosing]=useState(false)
  const query=useQuery<Usage>('usage',online)
  useEffect(()=>{
    if(!online||query.busy||!query.value?.loading)return
    const id=setTimeout(()=>void query.run(),3000)
    return ()=>clearTimeout(id)
  },[online,query.busy,query.value,query.run])
  const accounts=users.value?.accounts||[]
  const current=accounts.find(a=>a.id===scope)
  const group=[1,5,15][range]
  const series=(query.value?.series||[]).filter(s=>!current||s.id===current.id)
  const buckets=Array.from({length:range===0?7:6},(_,i)=>{
    const from=(range===0?7:6)*group-i*group-1
    const days=Array.from({length:group},(_,j)=>datesAgo(from-j))
    const items=series.map(s=>({id:s.id,n:sum(days.map(d=>s.daily[d]))}))
    return {label:monthDay(days[0]), span:monthDay(days[0])+(range?' – '+monthDay(days.at(-1)!):''),items,n:sum(items.map(it=>it.n))}
  })
  const selected=buckets[index]
  const max=Math.max(1,...buckets.map(b=>b.n||0))
  const choose=(id?:number)=>{setScope(id);setChoosing(false)}
  return <>
    <div className="heading spread"><b>统计账号</b>
      <button className="secondary sm" onClick={()=>setChoosing(true)}>{current?.name||'全部账号'} <ChevronDown/></button>
    </div>
    <Segments inset options={['近 7 天','近 30 天','近 90 天']} current={range} select={r=>{setRange(r);setIndex(r?5:6)}}/>
    <div className="scroll pad">
      {query.error&&<Problem message={query.error} retry={()=>void query.run()}/>}
      <div className="quota"><div className="tiny muted">累计 Token</div><div className="number">{amount(sum(buckets.map(b=>b.n)))}</div>
        <div className="line spread"><div>今日上报 <b>{amount(sum(series.map(s=>s.daily[datesAgo(0)])))}</b></div>
          <div>本机估算 · 全部 <b>{amount(query.value?.localToday)}</b></div></div>
      </div>
      <div className="line spread"><b>用量趋势</b>
        <button className="link" disabled={!online||query.busy} onClick={()=>query.run()}><RefreshCw/>{query.busy||query.value?.loading?'同步中':'刷新'}</button>
      </div>
      <div className="chart">
        {buckets.map((b,i)=><button key={i} className={i===index?'sel':''} aria-pressed={i===index} onClick={()=>setIndex(i)}>
          <b style={{height:Math.max(b.n===undefined?0:1,86*(b.n||0)/max)+'%'}}><i/></b>{b.label}
        </button>)}
      </div>
      <div className="line spread"><b>{selected.span}</b><b>{amount(selected.n)} Token</b></div>
      {accounts.filter(a=>!current||a.id===current.id).map(a=>{
        const n=selected.items.find(i=>i.id===a.id)?.n
        return <div key={a.id} className="line"><Avatar a={a}/><span className="grow txt">{a.name}</span>
          <b>{amount(n)}</b>{!current&&n!==undefined&&!!selected.n&&<span className="tiny muted">{Math.round(n/selected.n*100)}%</span>}</div>
      })}
    </div>
    {choosing&&<Sheet title="统计账号" close={()=>setChoosing(false)}><Row icon={Users} title="全部账号" checked={!current} onClick={()=>choose()}/>
      {accounts.map(a=><Row icon={User} key={a.id} title={a.name} checked={a.id===current?.id} onClick={()=>choose(a.id)}/>)}</Sheet>}
  </>
}
