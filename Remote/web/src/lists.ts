const marker=/^([ \t]*)(?:(\d{1,8})([.．、)）])|([-+*•])(?=[ \t]|$))([ \t]*)(.*)$/u

export type Edit={text:string,caret:number}

export function continueList(text:string,start:number,end=start):Edit|undefined{
  const top=start?text.lastIndexOf('\n',start-1)+1:0
  const before=text.slice(top,start)
  const parts=marker.exec(before)
  if(!parts)return
  const [,indent,number,sep,bullet,gap,body]=parts
  let fence=''
  for(const line of text.slice(0,top).split('\n')){
    const ticks=/^\s*(`{3,}|~{3,})/.exec(line)?.[1]
    if(!ticks)continue
    if(!fence)fence=ticks
    else if(ticks.startsWith(fence))fence=''
  }
  if(fence)return
  if(!body.trim()&&text.slice(end).split('\n',1)[0].trim()===''){
    return {text:text.slice(0,top)+text.slice(end),caret:top}
  }
  if(!body.trim()||!gap&&/[.．]/.test(sep)&&/^\d/.test(body))return
  const next=bullet??(String(Number(number)+1).padStart(number.length,'0')+sep)
  const check=bullet&&/^\[[ xX]\]\s/.test(body)?'[ ] ':''
  const left=text.slice(0,start)+'\n'+indent+next+gap+check
  return {text:left+text.slice(end),caret:left.length}
}

export function numberLines(text:string,start:number,end=start):Edit{
  const top=start?text.lastIndexOf('\n',start-1)+1:0
  const bottom=text.indexOf('\n',Math.max(start,end-1))
  const lines=text.slice(top,bottom<0?text.length:bottom).split('\n')
  const clear=lines.every(l=>/^[ \t]*\d+[.．、)）](?!\d)/.test(l))
  const updated=lines.map((line,i)=>{
    const clean=line.replace(/^([ \t]*)(?:\d+[.．、)）](?!\d)[ \t]*|[-+*•][ \t]+)/,'$1')
    return clear?clean:clean.replace(/^[ \t]*/,indent=>indent+(i+1)+'. ')
  })
  const block=updated.join('\n')
  return {text:text.slice(0,top)+block+(bottom<0?'':text.slice(bottom)),
    caret:top+block.length-(start===end?Math.max(0,Math.min(updated[0].length,lines[0].length-(start-top))):0)}
}
