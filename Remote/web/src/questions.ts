import type {Item,Question} from './data'

export type AnswerDraft={
  step:number,choices:Record<string,string[]>,notes:Record<string,string>,requestId:string
  clientAnswerId?:string
}

export type AnswerReceipt={threadId?:string,requestId?:string,failed?:string,pending?:boolean,unknown?:boolean}

export function sameAnswer(result:AnswerReceipt|undefined,threadId:string,requestId:string){
  return !!threadId&&!!requestId&&result?.threadId===threadId&&result.requestId===requestId&&
    !result.pending&&!result.unknown&&!result.failed
}

export function answerParts(id:string,draft:AnswerDraft){
  const note=draft.notes[id]?.trim()
  return [...(draft.choices[id]||[]),...(note?[note]:[])]
}

export function receivedQuestion(items:Item[],drafts:Record<string,AnswerDraft>|undefined,submitted:string){
  if(!submitted)return
  const item=items.find(i=>i.kind==='question'&&i.requestId===submitted&&i.answered===undefined)
  const draft=item&&drafts?.[item.id]
  if(!draft?.clientAnswerId||draft.requestId!==submitted||!item?.questions?.length)return
  const answers=Object.fromEntries(item.questions.map(q=>[q.id,answerParts(q.id,draft).join('\n')]))
  if(!Object.values(answers).every(Boolean))return
  return {...item,requestId:undefined,answers,answered:Object.values(answers).join('\n')}
}

export function formatAnswerDraft(questions:Question[],draft:AnswerDraft){
  return questions.map((q,index)=>{
    const value=answerParts(q.id,draft).join('\n')
    return value&&questions.length>1?(index+1)+'. '+value:value
  }).filter(Boolean).join('\n')
}

export function acknowledgedAnswer(items:Item[],id:string,draft:AnswerDraft,submitted:string){
  // A receipt can arrive before history changes. Keep the selection visible
  // and the ticket recoverable until the live card is replaced.
  if(submitted&&draft.requestId===submitted)return !items.some(i=>i.requestId===submitted&&i.answered===undefined)
  const normalized=(s:string)=>s.trim().replace(/\r\n?/g,'\n').normalize()
  const keys=[...new Set([...Object.keys(draft.choices),...Object.keys(draft.notes)])]
  const answers=keys.map(key=>({key,text:answerParts(key,draft).join('\n')})).filter(answer=>answer.text)
  return items.some(item=>{
    if(item.kind!=='question'||item.answered===undefined||item.id!==id&&item.replyTo!==id)return false
    // A history page may contain just the reply. Never clear a different draft saved on the phone.
    if(!answers.length)return true
    if(item.answers)return answers.every(({key,text})=>typeof item.answers![key]==='string'&&normalized(item.answers![key])===normalized(text))
    return answers.length===1&&normalized(answers[0].text)===normalized(item.answered)
  })
}

const envelope=/^\s*<send_user_message_question_reply>\s*([\s\S]*?)\s*<\/send_user_message_question_reply>\s*$/u

function unpack(item:Item):Item[]{
  if(item.kind!=='user'||!item.text.includes('<send_user_message_question_reply>'))return [item]
  const payload=envelope.exec(item.text)?.[1]
  if(!payload)return [item]
  const groups=new Map<string,Item>()
  try{
    const records=JSON.parse(payload)
    if(!Array.isArray(records))return [item]
    for(const row of records){
      if(typeof row?.answer!=='string'||typeof row?.questionItemId!=='string')return [item]
      const parts=JSON.parse(row.questionItemId)
      if(!Array.isArray(parts)||parts.length!==3||parts[0]!=='request_user_input_async')return [item]
      const [,call,index]=parts
      if(typeof call!=='string'||!call||!Number.isSafeInteger(index)||index<0)return [item]
      const card:Item=groups.get(call)??{id:'reply-'+call,kind:'question',text:'已回答',questions:[],replyTo:call,answers:{}}
      const id=String(index)
      if(!Object.hasOwn(card.answers!,id))card.questions!.push({id,question:typeof row.question==='string'?row.question:''})
      card.answers![id]=row.answer
      card.answered=Object.values(card.answers!).join('\n')
      groups.set(call,card)
    }
  }catch{return [item]}
  return groups.size?[...groups.values()]:[item]
}

// Keep wire ids intact for delta pages. Join answers after merging cached and live history.
export function resolveQuestions(items:Item[]):Item[]{
  const rows=items.flatMap(unpack)
  const answers=new Map<string,Item>()
  const questions=new Set<string>()
  for(const row of rows){
    if(row.replyTo){
      const last=answers.get(row.replyTo)
      answers.set(row.replyTo,last?{...row,answers:{...last.answers,...row.answers}}:row)
    }else if(row.kind==='question')questions.add(row.id)
  }
  const result:Item[]=[]
  for(const row of rows){
    if(row.replyTo&&questions.has(row.replyTo))continue
    const reply=row.kind==='question'?answers.get(row.id):undefined
    if(!reply){result.push(row);continue}
    const values={...row.answers,...reply.answers}
    result.push({...row,text:'已回答',requestId:undefined,answers:values,answered:Object.values(values).join('\n')||reply.answered})
  }
  return result
}

export function answerFor(item:Item,index:number){
  const q=item.questions?.[index]
  if(!q)return
  const lines=item.answered?.split('\n')
  const text=item.answers?.[q.id]??(item.questions?.length===1?item.answered:lines?.length===item.questions?.length?lines?.[index]:undefined)
  if(text===undefined)return
  const selected=q.options?.find(({label})=>text===label||text.startsWith(label+'\n'))?.label
  return {selected,note:selected?text.slice(selected.length).trim():text}
}
