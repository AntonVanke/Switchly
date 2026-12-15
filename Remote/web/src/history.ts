import type {History,Item,Thread,Phase} from './data'

export function settledState(state:Phase,durationMs?:number):Phase{
  return state==='waiting'&&durationMs!=null?'idle':state
}

export function settleHistory(page:History):History{
  const state=settledState(page.state,page.durationMs)
  if(state!=='idle'&&state!=='paused'&&state!=='failed')return page
  if(state===page.state&&!page.turnId&&!page.steerTurnId&&!page.canSteer&&
      !page.items.some(i=>i.requestId||i.decisions||i.streaming))return page
  const {turnId,steerTurnId,canSteer,...rest}=page
  return {...rest,state,items:page.items.map(archivedItem)}
}

export function joinIndex(older:Thread[],latest:Thread[]){
  const rows=new Map(older.map(t=>[t.id,t]))
  for(const t of latest){
    const old=rows.get(t.id)
    if(old&&t.cachedAt&&old.updatedAt>t.updatedAt)continue
    const sameProject=t.project&&old?.project===t.project&&t.projectId===old.projectId
    rows.set(t.id,{...t,state:settledState(t.state,t.durationMs),cwd:t.cwd??(sameProject?old.cwd:undefined)})
  }
  return Array.from(rows.values()).sort((a,b)=>b.updatedAt-a.updatedAt)
}

function distinct(rows:Item[]){
  return Array.from(new Map(rows.map(i=>[i.id,i])).values())
}

export function archivedItem(item:Item){
  if(!item.requestId&&!item.decisions&&!item.streaming)return item
  const {requestId,decisions,streaming,...saved}=item
  return saved
}

function unclip(previous:string|undefined,current:string|undefined){
  if(previous&&(!current||current.endsWith('…')&&previous.startsWith(current.slice(0,-1))&&previous.length>current.length))
    return previous
  return current
}

// A window may move by more than a page while the phone is offline.
export function joinHistory(older:History|undefined,latest:History,partial=!!latest.partial):History{
  if(!older?.items.length)return latest
  if(!latest.items.length)return {...latest,items:older.items.map(archivedItem),cursor:older.cursor,gaps:older.gaps}
  if(!partial&&!latest.cursor&&!latest.gaps?.length)return latest
  const ids=new Set(latest.items.map(i=>i.id))
  const overlap=older.items.findIndex(i=>ids.has(i.id))
  const prefix=overlap<0?older.items:older.items.slice(0,overlap)
  let tail=latest.items
  if(partial&&overlap>=0){
    const saved=new Map(older.items.slice(overlap).map(row=>[row.id,row]))
    tail=tail.map(row=>{
      const prior=saved.get(row.id)
      if(!prior||prior.kind!==row.kind)return row
      return {...row,text:unclip(prior.text,row.text)??row.text,detail:unclip(prior.detail,row.detail)}
    })
  }
  const retained=new Set(prefix.map(i=>i.id))
  const gaps=older.gaps?.filter(g=>retained.has(g.before)||g.before===latest.items[0].id)??[]
  if(overlap<0&&latest.cursor)gaps.push({before:latest.items[0].id,cursor:latest.cursor})
  for(const gap of latest.gaps??[])if(!gaps.some(g=>g.before===gap.before))gaps.push(gap)
  const cursor=prefix.length?older.cursor:latest.cursor??(partial?older.cursor:undefined)
  return {...latest,items:[...prefix.map(archivedItem),...tail],cursor,gaps:gaps.length?gaps:undefined}
}

export function insertHistory(current:History,page:History,cursor:string):History{
  const before=current.gaps?.find(g=>g.cursor===cursor)?.before
  const boundary=before?current.items.findIndex(i=>i.id===before):0
  if(boundary<0||!before&&current.cursor!==cursor)return current
  const earlier=current.items.slice(0,boundary)
  const older=joinHistory({items:earlier,state:current.state,cursor:current.cursor},page)
  const items=distinct([...older.items,...current.items.slice(boundary)])
  const ids=new Set(items.map(i=>i.id))
  const gaps=current.gaps?.filter(g=>g.cursor!==cursor&&ids.has(g.before))??[]
  if(!page.items.length&&before&&page.cursor&&page.cursor!==cursor)gaps.push({before,cursor:page.cursor})
  for(const gap of older.gaps??[])if(!gaps.some(g=>g.before===gap.before))gaps.push(gap)
  return {...current,items,cursor:older.cursor,gaps:gaps.length?gaps:undefined}
}
