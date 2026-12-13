export type SendMode='follow'|'steer'

export function routeSend(mode:SendMode, active:boolean, canQueue:boolean, canSteer:boolean, pending:boolean){
  if(!active)return canQueue&&pending?'enqueue':'send'
  if(mode==='follow'&&canQueue)return 'enqueue'
  return canSteer?'steer':'unavailable'
}

export function formatElapsed(ms:number){
  const s=Math.max(0,Math.floor(ms/1000))
  const pair=(n:number)=>String(n).padStart(2,'0')
  return (s>=3600?pair(Math.floor(s/3600))+':':'')+pair(Math.floor(s/60)%60)+':'+pair(s%60)
}
