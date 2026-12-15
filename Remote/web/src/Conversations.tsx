import {useState, type CSSProperties} from 'react'
import {Brain, CheckCheck, ChevronDown, CircleHelp, CircleAlert, Folder, Hourglass, MessagesSquare, Pause, Plus, RefreshCw, Search, ShieldCheck, SquarePen, Terminal, X} from 'lucide-react'
import {type Phase, type Thread, running, useThreads} from './data'
import {IconButton, Segments, Problem, shortTime} from './ui'
import {Elapsed} from './Elapsed'

export const phases = {
  idle: ['已完成',CheckCheck,'mid'], running:['正在执行',Terminal,'jade'], thinking:['正在思考',Brain,'violet'],
  waiting:['等待回答',CircleHelp,'amber'], reconnecting:['任务重连',RefreshCw,'bad'], modelBusy:['模型繁忙',Hourglass,'amber'], failed:['执行异常',CircleAlert,'bad'],
  paused:['已暂停',Pause,'mid'], approval:['等待确认',ShieldCheck,'amber'], answered:['已回答',CheckCheck,'jade']
} as const
export type Selection = Pick<Thread,'id'|'title'|'project'|'cwd'|'projectId'> & Partial<Pick<Thread,'snippet'|'updatedAt'|'state'|'startedAt'|'modelBusy'>> & {sentFrom?:number}
export const newSelection = (project = '', cwd?:string, projectId?:string):Selection => ({id:'',title:'新对话',project,cwd,projectId})
export type DisplayPhase=Phase|'approval'|'answered'
function phaseKey(state:DisplayPhase,modelBusy?:boolean){
  return state==='reconnecting'&&modelBusy?'modelBusy':state
}
export function Status({state,modelBusy}: {state:DisplayPhase,modelBusy?:boolean}) {
  const key=phaseKey(state,modelBusy)
  const [text,Icon,tone]=phases[key] || phases.idle
  return <span className="row" data-phase={key} style={{color:'var(--'+tone+')',gap:4}}><Icon />{text}</span>
}

type Props={current?:string,list:ReturnType<typeof useThreads>, open:(t:Selection)=>void, create:()=>void, online:boolean}
export function Conversations({current,list, open, create, online}:Props) {
  const [filter,setFilter]=useState(0)
  const [closed,setClosed]=useState<string[]>([])
  const [query,setQuery]=useState<string|null>(null)
  const grouped=new Map<string, Thread[]>()
  const q=query?.toLowerCase().trim()
  for(const t of list.rows) {
    if(filter===1 && t.state!=='waiting' || filter===2&&!running(t.state))continue
    if(q && ![t.project,t.title,t.snippet].join(' ').toLowerCase().includes(q))continue
    const group=t.project?t.projectId||t.cwd||t.project:''
    if(!grouped.has(group))grouped.set(group,[])
    grouped.get(group)!.push(t)
  }
  const catalog=new Map((list.projects||[]).map(p=>[p.id||p.cwd||p.name,p]))
  for(const [id,p] of catalog){
    if(!filter&&!grouped.has(id)&&(!q||p.name.toLowerCase().includes(q)))grouped.set(id,[])
  }
  const projects=Array.from(grouped.entries()).sort(([a],[b])=>Number(!a)-Number(!b))
  return <>
    <div className="heading spread"><h1 className="pageTitle">对话</h1><div className="row">
      {query===null&&<IconButton icon={Search} label="搜索对话" onClick={()=>{setFilter(0);setQuery('')}} />}
      <IconButton icon={SquarePen} label="新建对话" kind="circle" onClick={create} disabled={!online} />
    </div></div>
    {query!==null?<div className="searchBar row inset">
      <div className="search row grow"><Search/><input type="search" enterKeyHint="search" autoComplete="off" aria-label="搜索项目与对话" autoFocus
        placeholder="搜索项目与对话" value={query} onChange={e=>setQuery(e.target.value)} onKeyDown={e=>{if(e.key==='Escape')setQuery(null)}}/>
        {query&&<button type="button" aria-label="清空搜索" onPointerDown={e=>e.preventDefault()} onClick={()=>setQuery('')}><X/></button>}
      </div>
      <button className="link" onClick={()=>setQuery(null)}>取消</button></div>
      :<Segments inset current={filter} select={setFilter} options={['全部',<>待处理 <b className="count">{list.rows.filter(t=>t.state==='waiting').length}</b></>, '运行中 '+list.rows.filter(t=>running(t.state)).length]} />}
    <div className="scroll groups">
      {list.error && <Problem message={list.error} retry={()=>void list.refresh()} />}
      {projects.map(([id,threads],index)=>{
        const meta=catalog.get(id)
        const project=meta?.name??threads[0]?.project??''
        const cwd=meta?meta.cwd:threads[0]?.cwd
        const projectId=meta?.id??threads[0]?.projectId
        const folded=closed.includes(id)&&!q
        return <section key={id}>
          <div className="sect" style={{'--folder':'var(--'+(id?['blue','violet','jade'][index%3]:'mid')+')'} as CSSProperties}>
            <button className="groupBtn" aria-expanded={threads.length?!folded:undefined} disabled={!threads.length&&(!online||!!meta?.issue)} onClick={()=>threads.length?setClosed(folded?closed.filter(x=>x!==id):[...closed,id]):open(newSelection(project,cwd,projectId))}>
              {id?<Folder />:<MessagesSquare />}<b className="txt">{project||'未归入项目'}</b>
              {!!threads.length&&<span className="tiny"><ChevronDown/></span>}</button>
            {(!project||projectId||cwd)&&<IconButton icon={Plus} kind="" label={'新建对话 '+project} disabled={!online||!!meta?.issue} onClick={()=>open(newSelection(project,cwd,projectId))} />}
          </div>
          <div className="foldRows" inert={folded}><div>{threads.map(t=>{
            const [label,Icon,tone]=phases[phaseKey(t.state,t.modelBusy)]||phases.idle
            return <button key={t.id} aria-current={t.id===current?'page':undefined} className="conv" style={{'--tone':'var(--'+tone+')'} as CSSProperties} onClick={()=>open(t)}>
              <span className="mark"><Icon /></span><div className="grow">
                <div className="spread"><span className="ct txt">{t.title||'未命名对话'}</span><span className="when">{shortTime(t.updatedAt)}</span></div>
                <div className="snippet txt"><strong>{label}</strong>{running(t.state)&&<Elapsed task={t} ticking={online&&!t.cachedAt}/>}{t.snippet&&' · '+t.snippet}</div>
              </div>
            </button>
          })}</div></div>
        </section>
      })}
      {!projects.length&&!list.error&&<div className="empty">{list.busy?'正在同步…':!online?'等待 Mac 连接':q?'未找到对话':filter===1?'暂无待处理请求':filter===2?'暂无运行中的对话':'暂无对话'}</div>}
      {list.cursor&&<button disabled={!online||list.busy} className="link wide" onClick={()=>list.refresh(list.cursor)}>载入更多</button>}
    </div>
  </>
}
