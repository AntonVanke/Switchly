export type Turn={id:string,title:string,day:string,timestamp:number,tokens:number,input?:number,cached?:number,output?:number}
type Session={id:string,title:string,project:string,turns:Turn[]}
export type Report={today:string,partial:boolean,sessions:Session[],revision:string,removed?:string[]}
export type Entry=Session&{tokens:number}
const dayLabel=(day:string)=>Number(day.slice(5,7))+'/'+Number(day.slice(8))

export function mergeReport(previous:Report,next:Report):Report{
  if(!next.removed)return next
  const sessions=new Map(previous.sessions.map(row=>[row.id,row]))
  for(const id of next.removed)sessions.delete(id)
  for(const row of next.sessions)sessions.set(row.id,row)
  return {...next,sessions:[...sessions.values()]}
}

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
