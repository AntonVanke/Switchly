import {useEffect,useRef,useState} from 'react'
import {Folder,FolderPlus,MessagesSquare,Search,X} from 'lucide-react'
import {newSelection,type Selection} from './Conversations'
import {type Project,type Thread,useQuery} from './data'
import {client} from './transport'
import {Sheet,Row,Problem,errorText} from './ui'

type Props={online:boolean,open:(target:Selection)=>void,close:()=>void,refresh:()=>void,projects:Project[],rows:Thread[]}
type Catalog={projects:Project[],blockedReason?:string}

export function NewChat({online,open,close,refresh,projects,rows}:Props){
  const catalog=useQuery<Catalog>('projects',online)
  const [creating,setCreating]=useState(false)
  const [input,setInput]=useState('')
  const [query,setQuery]=useState('')
  const [busy,setBusy]=useState(false)
  const [error,setError]=useState('')
  const mounted=useRef(true),lock=useRef(false)
  useEffect(()=>{mounted.current=true;return ()=>{mounted.current=false}},[])
  const fallback=Array.from(new Map(rows.filter(t=>t.project&&(t.projectId||t.cwd)).map(t=>[
    t.projectId||t.cwd!,{name:t.project,id:t.projectId,cwd:t.cwd} as Project
  ])).values())
  const all=catalog.value?.projects??(projects.length?projects:fallback)
  const name=input.trim().normalize()
  const duplicate=all.some(p=>p.name.normalize().toLowerCase()===name.toLowerCase())
  const visibleName=name.replace(/[\u200c\u200d]/g,'')
  const invalid=!visibleName||name==='.'||name==='..'||/[\\/:\p{Cc}\p{Cf}\p{Zl}\p{Zp}]/u.test(visibleName)
    ||Array.from(name).length>80||new TextEncoder().encode(name).length>255
  const conflict=duplicate?'已有同名项目':input&&invalid?'请输入有效的项目名称，不能包含路径':''
  const reason=!online?'等待 Mac 连接':catalog.value?.blockedReason
  const disabled=busy||!catalog.value||!!reason||invalid||duplicate
  const select=(p:Project)=>open(newSelection(p.name,p.cwd,p.id))
  const create=async()=>{
    if(disabled||lock.current)return
    lock.current=true
    setBusy(true);setError('')
    try{
      const result=await client.request('createProject',{name})
      const p:Project=result?.project
      if(!p?.id||p.name!==name||p.issue)throw Error('请刷新项目列表核对')
      refresh()
      if(mounted.current)select(p)
    }catch(e){
      if(!mounted.current)return
      const latest=await catalog.run()
      if(!mounted.current)return
      const found=latest?.projects.filter(p=>p.name===name&&!p.issue&&p.id&&!all.some(old=>old.id===p.id))
      if(found?.length===1){refresh();select(found[0])}
      else setError(errorText(e))
    }finally{
      lock.current=false
      if(mounted.current)setBusy(false)
    }
  }
  const filter=query.trim().toLowerCase()
  const visible=all.filter(p=>[p.name,p.cwd].join(' ').toLowerCase().includes(filter))
  return <Sheet title={creating?'新建项目':'新建对话'} close={close}>
    {creating?<form className="newProject" onSubmit={e=>{e.preventDefault();void create()}}>
      <label className="search row"><Folder/><input aria-label="项目名称" autoFocus autoComplete="off" enterKeyHint="done"
        placeholder="项目名称" value={input} disabled={busy} onChange={e=>{setInput(e.target.value);setError('')}}
        onKeyDown={e=>{if(e.key==='Enter'&&e.nativeEvent.isComposing)e.preventDefault()}}/></label>
      <p className="blurb">在 Mac 上创建本地项目</p>
      {(reason||error||conflict)&&<Problem message={reason||error||conflict}/>}
      <div className="cta"><button type="button" className="secondary" disabled={busy} onClick={()=>{setCreating(false);setError('')}}>返回</button>
        <button type="submit" disabled={disabled} className="primary">{busy?'正在创建…':'创建项目'}</button></div>
    </form>:<>
      <Row icon={MessagesSquare} title="未归入项目" disabled={!online} onClick={()=>open(newSelection())}/>
      <Row icon={FolderPlus} title="新建项目" desc={reason} disabled={!!reason||!catalog.value} onClick={()=>setCreating(true)}/>
      {catalog.error&&<Problem message={catalog.error} retry={()=>void catalog.run()}/>}
      <div className="projectList">
        {!!all.length&&<div className="search row"><Search/><input type="search" enterKeyHint="search"
          aria-label="搜索项目" placeholder="搜索项目" autoComplete="off" value={query} onChange={e=>setQuery(e.target.value)}/>
          {!!query&&<button aria-label="清空搜索" onPointerDown={e=>e.preventDefault()} onClick={()=>setQuery('')}><X/></button>}
        </div>}
        {visible.map(p=><Row key={p.id||p.cwd} icon={Folder} title={p.name} desc={p.issue} disabled={!online||!!p.issue} onClick={()=>select(p)}/>)}
        {!visible.length&&<p className="blurb">{filter?'未找到项目':catalog.busy?'正在同步项目…':'暂无项目'}</p>}
      </div>
    </>}
  </Sheet>
}
