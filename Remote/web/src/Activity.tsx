import {CircleAlert,Command,FilePenLine,FileText,Images,ListChecks,Monitor,Search,Terminal} from 'lucide-react'
import {toggleOperation} from './motion'
import {Elapsed} from './Elapsed'
import {Gallery} from './Media'
import {Code} from './Code'
import {Status,type Selection,type DisplayPhase} from './Conversations'
import type {History,Item,Options} from './data'
import {Row,Sheet,shortTime} from './ui'

const levels:Record<string,string>={low:'低',medium:'中',high:'高',xhigh:'极高',ultra:'Ultra',minimal:'最低',none:'关闭',max:'最大',persistent:'持续',auto:'自动'}
export const normalizeDepth=(d:string)=>levels[d]||d

function category(item:Item){
  if(item.category)return item.category
  if(item.kind==='error')return 'error'
  if(item.title==='运行命令')return 'command'
  if(/^修改 \d+ 个文件$/.test(item.title||''))return 'change'
  return item.title||'其他活动'
}

function groups(items:Item[]){
  const grouped:{key:string,rows:Item[]}[]=[]
  for(const item of items){
    const key=category(item)
    const last=grouped.at(-1)
    if(last?.key===key)last.rows.push(item)
    else grouped.push({key,rows:[item]})
  }
  return grouped.map(({key,rows})=>{
    const done=rows.every(row=>row.text==='已完成')
    if(key==='read'||key==='change'){
      const files=new Set<string>()
      let count=0
      for(const row of rows){
        if(!row.files?.length){count+=Number(row.title?.match(/(\d+) 个文件/)?.[1]||0);continue}
        const names=new Map<string,number>()
        for(const name of row.files){
          const index=names.get(name)||0
          files.add(index+':'+name)
          names.set(name,index+1)
        }
      }
      count+=files.size
      const verb=key==='read'?'读取':'修改'
      return {key,rows,Icon:key==='read'?FileText:FilePenLine,title:(done?'已':'')+verb+(count?' '+count+' 个':'')+'文件'}
    }
    if(key==='image')return {key,rows,Icon:Images,title:'已查看 '+rows.length+' 张图片'}
    if(key==='command')return {key,rows,Icon:Terminal,title:(done?'已运行 ':'运行 ')+rows.length+' 条命令'}
    const Icon=key==='error'?CircleAlert:key==='搜索网页'?Search:key==='调用工具'?Command:ListChecks
    return {key,rows,Icon,title:(key==='error'?'执行异常':key)+(rows.length>1?' · '+rows.length:'')}
  })
}

export function activityTitle(items:Item[]){
  if(items.length===1&&!items[0].category)return items[0].title||items[0].text||'活动记录'
  const sections=groups(items)
  return sections.length<=2?sections.map(s=>s.title).join('，'):items.length+' 条活动记录'
}

function output(row:Item){
  if(!row.detail)return row.files?.join(' · ')||row.text
  return ['失败','已拒绝','执行中'].includes(row.text)?row.text+'\n'+row.detail:row.detail
}

type Props={
  state:DisplayPhase,host:string,connection:string,device:()=>void,close:()=>void,
  target:Selection,history?:History,models:Options['models'],logs:Item[],stop?:()=>void,reply?:()=>void
}

export function Activity({state,host,connection,device,close,target,history,models,logs,stop,reply}:Props){
  const sections=groups(logs)
  const model=models.find(m=>m.id===history?.model)?.name||history?.model
  const speed=history?.fast===undefined?'':history.fast?'快速':'标准'
  const settings=[model,speed,history?.depth&&normalizeDepth(history.depth)].filter(Boolean).join(' · ')
  return <Sheet title="活动详情" close={close}>
    <div className="spread">
      {history&&<b><Status state={state} modelBusy={history.modelBusy}/></b>}
      {history&&(history.startedAt||history.durationMs!=null)
        ?<Elapsed task={history} ticking={!history.cachedAt&&['running','thinking','reconnecting','waiting','approval'].includes(state)}/>
        :!!target.updatedAt&&<span className="sm muted">{shortTime(target.updatedAt)}</span>}
    </div>
    <div className="row details activityInfo">
      <span className="txt">{target.snippet||target.title}</span>
      {settings&&<span>· {settings}</span>}
    </div>
    {sections.map(({key,Icon,title,rows},index)=>
      <details className="operation" key={rows[0].id} open={index===sections.length-1}>
        <summary onClick={toggleOperation}><span className="row"><Icon/><span className="txt">{title}</span></span></summary>
        {key==='image'?<Gallery files={rows.map((r,n)=>({name:r.resource?'图片 '+(n+1):'图片已不可用',resource:r.resource,picture:'view/'+r.id}))}/>:
          <div className="code">{rows.map(row=>
            <Code key={row.id} activity text={output(row)} resource={row.detailKey}
              language={key==='change'?'diff':key==='command'?'bash':''}/>
          )}</div>}
      </details>
    )}
    {!sections.length&&<div className="details">暂无活动记录</div>}
    <Row icon={Monitor} title={host} desc={connection==='已连接'?'云端中继已连接':'云端中继 · '+connection} onClick={()=>{close();device()}}/>
    {reply&&<button className="primary wide" onClick={()=>{close();reply()}}>返回处理</button>}
    {stop&&<button className="danger wide" onClick={()=>{close();stop()}}>停止执行</button>}
  </Sheet>
}
