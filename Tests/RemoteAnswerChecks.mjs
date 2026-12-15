import {runWebFixture} from './RemoteWebFixture.mjs'

// The real card and hook run in Chromium, with no socket, account or desktop.
async function exercise({client,DeliveryUncertain,h,createRoot,useAnswer,Prompt}){
  const sleep=ms=>new Promise(resolve=>setTimeout(resolve,ms))
  const wait=async(check,name)=>{
    for(let n=0;n<80;n++){if(check())return;await sleep(50)}
    throw Error(name)
  }
  const root=createRoot(document.body.appendChild(document.createElement('main')))
  const threadId='phone'
  const label='😴 睡到自然醒'
  const item={id:'q',kind:'question',requestId:'phone/q',
    questions:[{id:'0',question:'选择一项',options:[{label:'去海边'},{label}]}]}
  const success={threadId,requestId:item.requestId}
  let writes=0,reads=0,generation=0,view
  let draft={files:[],text:'保留原草稿'}
  const render=()=>root.render(h(Card,{key:generation}))
  const change=(update,expected)=>{
    if(expected&&expected!==draft)return false
    const next=typeof update==='function'?update(draft):update
    if(next===draft)return false
    draft=next
    render()
    return true
  }
  function Card(){
    const online=client.status==='online'
    view=useAnswer({threadId,online,synced:online,receipts:true,items:[item],draft,change,refresh:()=>{}})
    return h(Prompt,{item:view.received??item,saved:draft.replies?.q,disabled:!online||!!view.submitted,
      submitting:!!view.answering,status:view.answering?view.status:'',
      edit:entry=>change({...draft,replies:{q:entry}}),answer:params=>void view.submit(item,params)})
  }
  const button=()=>document.querySelector('.cta .primary')
  const option=()=>document.querySelectorAll('.opt')[1]
  const ticket=()=>draft.replies?.q.clientAnswerId
  let reject,first,persist
  client.local={finishWrites:async key=>{
    if(key!==threadId)throw Error('wrong draft')
    if(!writes)await new Promise(resolve=>{persist=resolve})
  }}
  client.request=async(method,params)=>{
    if(method==='answer'){
      if(!ticket()||ticket()!==params.clientAnswerId||params.answers[0][0]!==label)throw Error('missing ticket or wrong choice')
      writes++
      if(writes>1)throw Error('expired')
      first=ticket()
      return new Promise((_,fail)=>{reject=fail})
    }
    if(method!=='answerStatus'||params.clientAnswerId!==first||params.answers)throw Error('unexpected request')
    reads++
    if(reads===1)return {pending:true}
    if(reads===2)return {...success,threadId:'other'}
    return success
  }
  client.set('online')
  render()
  await wait(()=>option()&&button().disabled,'empty answer')
  option().click()
  await wait(()=>!button().disabled,'selection')
  const field=document.querySelector('textarea')
  field.focus()
  const down=new PointerEvent('pointerdown',{bubbles:true,cancelable:true,pointerType:'touch'})
  if(button().dispatchEvent(down)||document.activeElement!==field)throw Error('keyboard shifted the submit target')
  button().click()
  button().click()
  await wait(()=>persist&&document.querySelector('section').inert,'waiting for storage')
  if(writes!==0)throw Error('submission before ticket storage')
  persist()
  await wait(()=>writes===1&&document.querySelector('section').inert,'one submission')
  client.set('offline');reject(new DeliveryUncertain('offline'));render()
  await wait(()=>view.status==='等待重连'&&ticket()===first,'retain answer across disconnect')
  generation++;render()
  await sleep(120)
  if(reads||!ticket())throw Error('offline lookup or lost ticket')
  client.set('online');render()
  await wait(()=>reads===2,'recheck')
  if(view.submitted||!ticket())throw Error('accepted another thread')
  await wait(()=>view.submitted===item.requestId,'confirmed receipt')
  if(button()||!document.querySelector('.previous .sel')||!document.body.innerText.includes('已回答'))throw Error('stale pending card after receipt')
  if(writes!==1||reads!==3||draft.text!=='保留原草稿')throw Error('replayed answer or modified composer')
  change({...draft,replies:{q:{...draft.replies.q,clientAnswerId:undefined}}})
  generation++;render()
  await wait(()=>button()&&!button().disabled,'new attempt')
  button().click()
  await wait(()=>view.error==='expired'&&!ticket(),'expired card')
  if(writes!==2||draft.replies.q.choices[0][0]!==label||button().disabled)throw Error('lost unconfirmed choice')
  client.local.finishWrites=async()=>{throw Error('full')}
  button().click()
  await wait(()=>view.error.includes('保存')&&!ticket(),'storage failure')
  if(writes!==2||!option().classList.contains('sel')||button().disabled)throw Error('lost answer after storage failure')
  root.unmount()
}

await runWebFixture(process.argv[2],'answer',[
  "import {createElement as h} from 'react'",
  "import {createRoot} from 'react-dom/client'",
  "import {client,DeliveryUncertain} from './transport'",
  "import {useAnswer} from './useAnswer'",
  "import {Prompt} from './Items'",
  'window.check=('+exercise.toString()+')({client,DeliveryUncertain,h,createRoot,useAnswer,Prompt})'
].join('\n'))
console.log('Keyboard focus, one answer per tap, remount, scoped receipt and retained choices passed')
