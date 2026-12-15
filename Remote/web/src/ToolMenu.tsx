import {useState} from 'react'
import {Blocks, BookOpen, ChartNoAxesColumn, Check, ChevronRight, ClipboardList, Command, Cuboid, FilePlus2, Image, Info, Layers, ListChecks, PencilLine, Search, Server, Target, X, Zap, type LucideIcon} from 'lucide-react'
import {useQuery, type Draft, type Options, type Tool} from './data'
import {Sheet,Problem,errorText} from './ui'
import './tools.css'

type Action='commands'|'photos'|'files'|'draw'|'model'|'activity'|'usage'|'goal'|'fast'
type Props={commands:boolean,draft:Draft,patch:(d:Partial<Draft>)=>void,close:()=>void,action:(k:Action)=>void,
  catalog:ReturnType<typeof useQuery<Options>>,active:boolean,threadId:string,model?:string,fast?:boolean,canFast?:boolean}
type CommandRow={icon:LucideIcon,name:string,desc?:string,checked?:boolean,run:()=>void}
const categories=['全部','插件','技能','应用','MCP']
const icons=[Command,Blocks,BookOpen,Cuboid,Server]
const groups=['','plugin','skill','app','mcp']
function group(t:Tool){return Math.max(1,groups.indexOf(t.category||'plugin'))}

export function ToolMenu({commands,draft,patch,close,action,catalog,active,threadId,model,fast,canFast}:Props){
  const [search,setSearch]=useState('')
  const [filter,setFilter]=useState(0)
  const [detail,setDetail]=useState('')
  const query=search.trim().toLowerCase()
  const all=catalog.value?.tools||[]
  const tools=all.filter(t=>(!filter||filter===group(t))&&[t.name,t.description,t.action,t.server].join(' ').toLowerCase().includes(query))
    .sort((a,b)=>group(a)-group(b))
  const options:CommandRow[]=[]
  const add=(icon:LucideIcon,name:string,key:Action,desc?:string)=>options.push({icon,name,desc,run:()=>action(key)})
  if(!commands){
    add(Image,'照片与拍摄','photos')
    add(FilePlus2,'文件','files','从设备中选择附件')
    add(PencilLine,'绘图','draw','画草图或添加文字')
  }
  if(commands){
    add(Layers,'模型与思考','model',model)
    if(!active&&canFast)add(Zap,'快速模式','fast',fast?'切换至标准速度':'提高生成速度')
    if(threadId)add(ListChecks,'活动详情','activity','查看任务状态和执行记录')
    add(ChartNoAxesColumn,'用量统计','usage','查看各账号用量')
  }
  if(threadId)add(Target,'目标','goal','查看对话目标')
  if(catalog.value?.plan&&!active)options.push({icon:ClipboardList,name:'计划模式',desc:'先讨论方案和执行步骤',
    checked:!!draft.plan,run:()=>{patch({plan:!draft.plan});close()}})
  if(!commands)add(Command,'快捷指令','commands','模型、思考和用量')
  const pick=(tool:Tool)=>{patch({tool:tool.id===draft.tool?undefined:tool.id,toolName:tool.id===draft.tool?undefined:tool.name});close()}
  const visible=filter?[]:options.filter(o=>[o.name,o.desc].join(' ').toLowerCase().includes(query))
  return <Sheet title={commands?'快捷指令':'附件与工具'} close={close}>
    <div className="toolMenu">
      <div className="search row"><Search/><input value={search} placeholder="搜索快捷指令" aria-label="搜索快捷指令"
        onChange={e=>setSearch(e.target.value)}/>{search&&<button aria-label="清空搜索" onClick={()=>setSearch('')}><X/></button>}</div>
      {!filter&&<div className="actions">{visible.map(({name,icon:Icon,desc,checked,run})=>
        <button key={name} className="toolRow" onClick={run} aria-pressed={checked}><Icon/><b>{name}</b><span className="txt grow">{desc}</span>
          {checked===undefined?<ChevronRight/>:checked?<Check className="plus"/>:null}</button>)}</div>}
      {!!all.length&&<div role="group" aria-label="工具类型" className="kinds">
        {categories.map((c,n)=>(!n||all.some(t=>group(t)===n))&&<button key={c} aria-pressed={n===filter}
          onClick={()=>{setFilter(n);setDetail('')}}>{c}</button>)}
      </div>}
      {catalog.error?<Problem message={catalog.error} retry={()=>void catalog.run()}/>:catalog.busy&&!all.length?
        <div className="details">正在读取工具…</div>:!tools.length&&!visible.length&&<div className="details">{query?'未找到工具':'暂无可用工具'}</div>}
      {tools.map(t=>{
        const Icon=icons[group(t)]
        const open=detail===t.id
        return <div className={'toolLine'+(open?' expanded':'')} key={t.id}>
          <button className="toolRow" aria-pressed={t.id===draft.tool} onClick={()=>pick(t)}>
            <Icon/><span className="grow"><b>{t.name}</b>{(t.server||t.description)&&<small>{[t.server,t.action!==t.name?t.action:'',t.description].filter(Boolean).join(' · ')}</small>}</span>
            {t.id===draft.tool&&<Check className="plus"/>}
          </button>
          {(t.description||t.server)&&<button className="explain" aria-label={t.name+' 说明'} aria-expanded={open} onClick={()=>setDetail(open?'':t.id)}><Info/></button>}
        </div>
      })}
    </div>
  </Sheet>
}

export function GoalMenu({threadId,close}:{threadId:string,close:()=>void}){
  const query=useQuery<{goal?:{objective:string}}>('goal',true,0,0,threadId)
  return <Sheet title="对话目标" close={close}>
    {query.error?<Problem message={query.error} retry={()=>void query.run()}/>:<div className="messagePreview">
      {query.busy?'正在读取…':query.value?.goal?.objective||'请在 Mac 设置对话目标'}
    </div>}
  </Sheet>
}

export function newSketch(){
  const canvas=document.createElement('canvas')
  canvas.width=1440;canvas.height=1440
  const ctx=canvas.getContext('2d')!
  ctx.fillStyle='#fff';ctx.fillRect(0,0,canvas.width,canvas.height)
  return new Promise<File>((resolve,reject)=>canvas.toBlob(data=>data?resolve(new File([data],'草图.png',{type:'image/png'})):reject(Error('无法创建画布'))))
}
