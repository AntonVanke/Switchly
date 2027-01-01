import {useEffect,useState,type ReactNode} from 'react'
import {Check,ChevronDown,ChevronRight,RefreshCw,Trash2,TriangleAlert,User,Users} from 'lucide-react'
import {type Accounts, type Account, type Thread, type Usage, type Unit, running, useQuery} from './data'
import {client} from './transport'
import {Digits,Tokens} from './Numbers'
import {useUsageReport} from './useUsageReport'
import {errorText,IconButton, Problem, Row, Segments, Sheet} from './ui'

type UserData=ReturnType<typeof useQuery<Accounts>>
const units:Unit[]=['5h','7d','month']
const labels=['5 小时','7 天','月额度']
const date=(n:number,full=false)=>{
  const d=new Date(n*1000)
  return (d.getMonth()+1)+'/'+d.getDate()+(full?' '+d.toLocaleTimeString('zh-CN',{hour:'2-digit',minute:'2-digit',hour12:false}):'')
}
const tone=(n:number)=>n<=0?'var(--dim)':n<15?'var(--amber)':'var(--teal)'

function subscriptionReminder(account:Account){
  if(account.billingPending || !account.expiresAt)return
  const end=account.billingDay?new Date(account.billingDay+'T00:00:00'):new Date(account.expiresAt*1000)
  const today=new Date()
  const calendarDay=(d:Date)=>Date.UTC(d.getFullYear(),d.getMonth(),d.getDate())
  const days=(calendarDay(end)-calendarDay(today))/86400000
  if(!Number.isFinite(days)||days>3)return
  if(days<0)return account.renews?'续费日已过':'已到期'
  return (days===0?'今天':days===1?'明天':days+' 天后')+(account.renews?'续费':'到期')
}

export function Avatar({a}:{a:Account}){
  const colors=['#008a75','#3477d9','#9a5d31','#7651b7','#207e68','#637891']
  const initials=/^账号 \d+$/.test(a.name)?'A'+a.id:a.name.slice(0,2).toUpperCase()
  return <span className="avatar" style={{background:colors[Math.abs(a.id)%colors.length]}}>{initials}</span>
}
function Track({n}:{n:number}){
  return <div className="track"><div style={{transform:'scaleX('+Math.min(1,Math.max(0,n/100))+')',background:tone(n)}}/></div>
}

type Confirmation={account:number,name:string,current:boolean,confirmation:string}
function useRemoval(account:Account|undefined,users:UserData,online:boolean,close:()=>void){
  const [pending,setPending]=useState<Confirmation>()
  const [working,setWorking]=useState(false)
  const [issue,setIssue]=useState('')
  const disabled=!online||users.busy||users.value?.busy||working
  useEffect(()=>{setPending(undefined);setIssue('')},[online,account?.id,account?.current])
  const prepare=async()=>{
    if(!account)return
    setWorking(true);setIssue('')
    try{
      const target:Confirmation=await client.request('prepareAccountRemoval',{account:account.id},10000)
      if(target.account!==account.id||target.current!==account.current||!target.confirmation)throw Error('账号已变化，请重新选择')
      setPending(target)
    }catch(e){setIssue(errorText(e))}
    finally{setWorking(false)}
  }
  const remove=async()=>{
    if(!pending||disabled||account?.id!==pending.account||account.current!==pending.current)return
    setWorking(true)
    const updated=await users.run('removeAccount',{account:pending.account,confirmation:pending.confirmation})
    setPending(undefined);setWorking(false)
    if(updated&&!updated.accounts.some(a=>a.id===account.id))close()
  }
  const entry=<div className="removeEntry">
    {issue&&<Problem message={issue}/>}
    <button className="link" disabled={disabled} onClick={prepare}><Trash2/>从 Switchly 删除账号</button>
  </div>
  const cancel=()=>setPending(undefined)
  const confirm=pending&&account?.id===pending.account&&account.current===pending.current&&online&&
    <Sheet title="删除账号" close={cancel}>
    <section className="removeWarning" role="alert">
    <strong>确认删除 {pending.name}？</strong>
    <p>将从 Mac 的 Switchly 清除本地授权、网页数据、用量缓存和验证器密钥。请先备份验证器密钥。</p>
    <p>不会注销 ChatGPT 账号或关闭双重验证。{pending.current&&'当前 ChatGPT 客户端会保持登录。'}</p>
    <div className="cta">
      <button className="secondary" disabled={working} onClick={cancel}>取消</button>
      <button className="danger" disabled={disabled} onClick={remove}>{working?'正在删除…':'确认删除'}</button>
    </div>
    </section>
    </Sheet>
  return {entry,confirm}
}

function remainingTime(resetAt:number,now:number){
  const minutes=Math.ceil((resetAt*1000-now)/60000)
  if(minutes<=0)return '已到重置时间'
  const hours=Math.floor(minutes/60),days=Math.floor(hours/24)
  if(days)return '还有 '+days+' 天'+(hours%24?' '+hours%24+' 小时':'')
  if(hours)return '还有 '+hours+' 小时'+(minutes%60?' '+minutes%60+' 分钟':'')
  return '还有 '+minutes+' 分钟'
}

function QuotaDetails({account}:{account:Account}){
  const [now,setNow]=useState(Date.now)
  const credits=account.resetCredits
  const until=credits?Math.min(credits.validUntil,credits.nextExpiry??Infinity)*1000:0
  useEffect(()=>{
    let timer:number
    const tick=()=>{
      clearTimeout(timer)
      if(document.hidden)return
      const time=Date.now()
      setNow(time)
      timer=window.setTimeout(tick,until>time?Math.min(60000,until-time):60000)
    }
    tick()
    document.addEventListener('visibilitychange',tick)
    return ()=>{clearTimeout(timer);document.removeEventListener('visibilitychange',tick)}
  },[until])
  return <div className="block">
    {account.billingPending&&['login','mismatch'].includes(account.billingStatus||'')&&
      <div className="details">请在 Mac 的 Switchly 中打开此账号的网页版，登录对应账号后会自动核对订阅日期。</div>}
    {units.map((id,j)=>{
    const q=account.quotas[id]
    return <div key={id}>
      <div className="spread line"><span>{labels[j]}</span><div className="grow"><Track n={q?.remaining??0}/></div>
        <b><Digits value={q?.remaining===undefined?'-':q.remaining+'%'}/></b></div>
      {q?.resetAt&&<div className="tiny muted spread quotaReset">
        <span><Digits value={date(q.resetAt,true)}/> 重置</span><Digits value={remainingTime(q.resetAt,now)}/>
      </div>}
    </div>
  })}
    {credits&&now<until&&<div className="spread line quotaReset">
      <span>可用重置</span>
      {credits.nextExpiry&&<span className="tiny muted">最早到期 <Digits value={date(credits.nextExpiry,true)}/></span>}
      <b><Digits value={credits.count}/> 次</b>
    </div>}
  </div>
}

export function AccountOverview({users,online,threads,speed}:{users:UserData,online:boolean,threads:Thread[],speed:ReactNode}){
  const [expiredOnly,filter]=useState(false)
  const [expanded,expand]=useState<number>()
  const accounts=users.value?.accounts??[]
  const current=accounts.find(a=>a.current)
  const expired=accounts.filter(a=>a.authorizationExpired)
  const filtered=expiredOnly&&expired.length>0
  const ordered=users.value?.currentFirst&&current?[current,...accounts.filter(a=>!a.current)]:accounts
  const rows=filtered?expired:ordered
  const live=threads.filter(t=>!t.cachedAt&&running(t.state))
  const waiting=threads.filter(t=>!t.cachedAt&&t.state==='waiting').length
  const status=users.value?.accountStatus
  const state=!online?'离线':waiting?'待处理':live.some(t=>t.state==='running')?'执行中':
    live.some(t=>t.state==='thinking')?'思考中':live.length?'重连中':
    status?.title??(expired.length?'授权失效':!users.value?'-':current?'空闲':'未登录')
  const color=!online?'mid':waiting?'amber':live.length?'jade':
    ['授权失效','额度用尽'].includes(state)?'bad':state==='空闲'?'ok':'amber'
  const quota=(a:Account)=>{
    if(a.authorizationExpired)return
    if(status||a.displayQuota)return a.displayQuota
    const unit=units.find(u=>a.quotas[u])
    if(unit)return {...a.quotas[unit]!,label:labels[units.indexOf(unit)]}
  }
  const active=current&&quota(current)
  const name=(a:Account)=>accounts.some(x=>x.id!==a.id&&x.name===a.name)?'账号 '+a.id+' · '+a.name:a.name
  useEffect(()=>{if(!expired.length)filter(false)},[expired.length])
  return <div className="scroll overview"><div>
    <section className="ovSummary">
      <div className="ovCurrent row">
        {current&&<Avatar a={current}/>}
        <div className="grow"><div className="tiny muted">当前账号</div>
          <b className="txt">{current?name(current):users.value?'未登录':'-'}</b>
          {current&&<div className="tiny muted">{current.plan} · {current.authorizationExpired?'授权失效':
            active?<>{active.label}剩余 <Digits value={active.remaining+'%'}/></>:'额度未知'}</div>}
        </div>
      </div>
      <div className="ovStatus">
        <div className="tiny muted">当前状态</div>
        <strong><i style={{background:'var(--'+color+')'}}/>{state}</strong>
        {online&&<div className="tiny muted">待处理 <Digits value={waiting}/> · 运行中 <Digits value={live.length}/></div>}
      </div>
      {speed}
    </section>
    <div className="ovHeading spread">
      <b>账号 <span className="tiny muted">{accounts.length}</span></b>
      <div className="row">{!!expired.length&&<button className="ovInvalid tiny" onClick={()=>filter(!filtered)}>
        {filtered?'显示全部':<><TriangleAlert/>{expired.length} 个账号授权失效</>}
      </button>}
      {users.value?.accountActions&&<IconButton icon={RefreshCw} label="刷新额度" disabled={!online||users.busy||users.value.busy||users.value.refreshing} onClick={()=>void users.run('refresh')}/>}</div>
    </div>
    {users.error&&<Problem message={users.error} retry={()=>void users.run()}/>}
    {users.value?.refreshing&&<div className="tiny muted" role="status">正在刷新额度…</div>}
    {users.value&&!accounts.length&&<div className="empty">请在 Mac 上添加账号</div>}
    {rows.map(a=>{
      const q=quota(a)
      const open=expanded===a.id
      const reminder=subscriptionReminder(a)
      return <section key={a.id} className={'ovItem'+(a.current?' ovActive':'')+(a.authorizationExpired?' ovExpired':'')}>
        <button aria-expanded={open} className="ovRow" onClick={()=>expand(open?undefined:a.id)}>
          <Avatar a={a}/>
          <div className="grow">
            <div className="spread"><b className="txt">{name(a)}</b>
              {a.authorizationExpired?<span className="expiredLabel">授权失效</span>:
                <strong className="ovQuota">{q&&<small>{q.label}</small>}<Digits value={q?q.remaining+'%':'-'}/></strong>}
            </div>
            {q&&<Track n={q.remaining}/>}
            <div className="ovMeta tiny muted">
              {a.current&&<span className="ovSigned">当前登录</span>}
              <span>{a.plan}</span>
              {a.billingPending?<span className={a.billingStatus==='login'?'ovReminder':''}>{a.billingMessage||'订阅日期待核对'}</span>:!!a.expiresAt&&<span className={reminder?'ovReminder':''}>
                <Digits value={a.billingDay??date(a.expiresAt)}/> {reminder??(a.renews?'续费':'到期')}
              </span>}
            </div>
          </div>
          <ChevronDown/>
        </button>
        {open&&(a.authorizationExpired?<div className="expiredInfo"><TriangleAlert/>请在 Mac 的 Switchly 中重新授权此账号</div>:
          <QuotaDetails account={a}/>)}
      </section>
    })}
  </div></div>
}

export function AccountPage({users,online,wide,showStats,initial}:{initial?:number,users:UserData,online:boolean,wide:boolean,showStats:(id:number)=>void}){
  const [unit,setUnit]=useState(1)
  const [picked,setPicked]=useState<number|undefined>(initial)
  const accounts=users.value?.accounts??[]
  const loggedIn=accounts.some(a=>a.current)
  const [expiredOnly,setExpiredOnly]=useState(false)
  const expired=accounts.filter(a=>a.authorizationExpired)
  const filtered=expiredOnly&&expired.length>0
  const rows=filtered?expired:accounts
  const account=rows.find(a=>a.id===picked)??(wide?(rows.find(a=>a.current)??rows[0]):undefined)
  useEffect(()=>{if(!expired.length)setExpiredOnly(false)},[expired.length])
  const enabled=users.value?.accountActions===true
  const title=account?.current?'当前账号':enabled&&account?.authorized?'切换账号':'账号详情'
  const displayName=(a:Account)=>accounts.some(x=>x.id!==a.id&&x.name===a.name)?
    '账号 '+String(a.id).padStart(2,'0')+' · '+a.name:a.name
  const allowed=online&&enabled&&!users.busy&&!users.value?.busy
  const progress=users.value?.progress||(users.value?.refreshing?'正在刷新额度…':'')
  const change=(mode:'now'|'wait'|'resume')=>{
    if(allowed&&account?.authorized&&!account.current)void users.run('switch',{account:account.id,mode})
  }
  const close=()=>setPicked(undefined)
  const removal=useRemoval(account,users,online,close)
  const details=account&&<>
      <div className="row accountHeading"><Avatar a={account}/><div className="grow"><b>{displayName(account)}</b>
        <div className="subtitle">{account.plan}{account.billingPending?' · '+(account.billingMessage||'订阅日期待核对'):
          account.expiresAt&&<> · <Digits value={account.billingDay??date(account.expiresAt)}/> {account.renews?'续费':'到期'}</>}
        </div></div></div>
      {account.authorizationExpired?<div className="expiredInfo" role="status"><TriangleAlert/><div>
        <strong>授权失效</strong><div>请在 Mac 的 Switchly 中选择此账号，点「重新授权」。</div>
      </div></div>:<QuotaDetails account={account}/>}
      {!wide&&users.error&&<Problem message={users.error}/>}
      {!wide&&progress&&<div className="line plus" role="status">{progress}</div>}
      {!wide&&!progress&&users.value?.notice&&<div className="details" role="status">{users.value.notice}</div>}
      {!account.current&&!account.authorizationExpired&&enabled&&(!account.authorized?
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
      {users.value?.accountRemoval&&removal.entry}
    </>
  return <>
    <div className="heading spread"><h1 className="pageTitle">账号</h1>
      <IconButton label="刷新额度" icon={RefreshCw} disabled={!allowed||users.value?.refreshing} onClick={()=>void users.run('refresh')}/></div>
    <div className="accountLayout">
    <section className="base accountList">
    <Segments inset options={labels} current={unit} select={setUnit}/>
    {expired.length>0&&<button className="expiredSummary" aria-pressed={filtered}
      onClick={()=>{setExpiredOnly(!filtered);setPicked(undefined)}}>
      <TriangleAlert/><strong className="grow"><Digits value={expired.length}/> 个账号授权失效</strong>
      <span>{filtered?'查看全部':'仅看失效'}</span><ChevronRight/>
    </button>}
    <div className="scroll pad">
      {users.error&&<Problem message={users.error} retry={()=>void users.run()}/>}
      {online&&users.value&&!enabled&&<div className="details">请将 Mac 上的 Switchly 更新至 0.30.1 或更高版本，以刷新额度和切换账号。</div>}
      {progress&&<div role="status" className="line plus">{progress}</div>}
      {!progress&&users.value?.notice&&<div className="details" role="status">{users.value.notice}</div>}
      {users.value?.removalNotice&&<Problem message={users.value.removalNotice}/>}
      {users.value&&!users.value.accounts.length&&<div className="empty">请在 Mac 上添加账号</div>}
      {rows.map(a=>{
        const q=a.quotas[units[unit]]
        const remaining=q?.remaining
        const reminder=subscriptionReminder(a)
        return <button className={'acrow'+(a.authorizationExpired?' expiredAccount':'')} key={a.id} aria-current={wide&&account?.id===a.id||undefined}
          onClick={()=>{setPicked(a.id)}}>
          <Avatar a={a}/>{a.authorizationExpired?<div className="grow">
            <div className="spread"><strong className="txt">{displayName(a)}</strong>
              <span className="expiredLabel"><TriangleAlert/>授权失效</span></div>
            <div className="tiny muted">{a.plan} · 请在 Mac 重新授权</div>
          </div>:<div className="grow"><div className="spread"><strong className="txt">{displayName(a)}</strong>
            <strong style={{color:tone(remaining??0)}}><Digits value={remaining===undefined?'-':remaining+'%'}/></strong></div>
            <div className="barSpace"><Track n={remaining??0}/></div>
            <div className="spread tiny muted"><span className="txt">
              {a.current?<b className="plus">当前登录</b>:a.recommended?<b className="plus">推荐</b>:a.plan}
              {a.billingPending&&a.billingMessage?<b className={a.billingStatus==='login'||a.billingStatus==='mismatch'?'expiring':''}> · {a.billingMessage}</b>:
                reminder&&<b className="expiring"> {reminder}</b>}
            </span><span>{q?.resetAt&&<><Digits value={date(q.resetAt,true)}/> 重置</>}</span></div>
          </div>}<span className="tiny faint"><ChevronRight/></span>
        </button>
      })}
    </div>
    </section>
      {wide&&account&&<section key={account.id} className="scroll accountDetail" aria-label="账号详情">
        <h2 className="sub">{title}</h2>
        {details}
      </section>}
    </div>
    {removal.confirm||(!wide&&account&&<Sheet key="details" title={title} close={close}>{details}</Sheet>)}
  </>
}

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
  const query=useUsageReport<Usage>('usage',online)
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
      <button className="secondary sm" onClick={()=>setChoosing(true)}><span className="txt">{current?.name||'全部账号'}</span><ChevronDown/></button>
    </div>
    <Segments inset options={['近 7 天','近 30 天','近 90 天']} current={range} select={r=>{setRange(r);setIndex(r?5:6)}}/>
    <div className="scroll pad">
      {query.error&&<Problem message={query.error} retry={()=>void query.run()}/>}
      <div className="quota"><div className="tiny muted">累计 Token</div><div className="number"><Tokens n={sum(buckets.map(b=>b.n))}/></div>
        <div className="line spread"><div>今日上报 <b><Tokens n={sum(series.map(s=>s.daily[datesAgo(0)]))}/></b></div>
          <div>本机估算 · 全部 <b><Tokens n={query.value?.localToday}/></b></div></div>
      </div>
      <div className="line spread"><b>用量趋势</b>
        <button className="link" disabled={!online||query.busy} onClick={()=>query.run()}><RefreshCw/>{query.busy||query.value?.loading?'同步中':'刷新'}</button>
      </div>
      <div className="chart">
        {buckets.map((b,i)=><button key={i} className={i===index?'sel':''} aria-pressed={i===index} onClick={()=>setIndex(i)}>
          <b style={{height:'86%',transform:'scaleY('+Math.max(b.n===undefined?0:.012,(b.n||0)/max)+')'}}><i/></b>{b.label}
        </button>)}
      </div>
      <div className="line spread"><b>{selected.span}</b><b><Tokens n={selected.n}/> Token</b></div>
      {accounts.filter(a=>!current||a.id===current.id).map(a=>{
        const n=selected.items.find(i=>i.id===a.id)?.n
        return <div key={a.id} className="line"><Avatar a={a}/><span className="grow txt">{a.name}</span>
          <b><Tokens n={n}/></b>{!current&&n!==undefined&&!!selected.n&&<span className="tiny muted"><Digits value={Math.round(n/selected.n*100)+'%'}/></span>}</div>
      })}
    </div>
    {choosing&&<Sheet title="统计账号" close={()=>setChoosing(false)}><Row icon={Users} title="全部账号" checked={!current} onClick={()=>choose()}/>
      {accounts.map(a=><Row icon={User} key={a.id} title={a.name} checked={a.id===current?.id} onClick={()=>choose(a.id)}/>)}</Sheet>}
  </>
}
