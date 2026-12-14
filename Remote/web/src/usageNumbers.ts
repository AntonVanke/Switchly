const decimal=new Intl.NumberFormat('zh-CN',{maximumFractionDigits:2})
const scales=[[1e4,'万'],[1e8,'亿'],[1e12,'万亿']] as const

export function tokenCount(n:number|undefined,precise=false){
  if(n===undefined)return '-'
  if(!precise&&n>=1e4){
    for(const [divisor,unit] of scales){
      const scaled=Math.round(n/(divisor/100))/100
      if(scaled<1e4||unit==='万亿')return decimal.format(scaled)+' '+unit
    }
  }
  return decimal.format(n)
}

// Keep the unit and stable digits still, with one animated run per changed value.
export function changedDigits(previous:string,label:string){
  let start=0,end=label.length,oldEnd=previous.length
  while(end&&oldEnd&&label[end-1]===previous[oldEnd-1]){end--;oldEnd--}
  while(start<end&&start<oldEnd&&label[start]===previous[start])start++
  if(end===start&&label!==previous&&label.length){
    if(start&&/\d/.test(label[start-1]))start--
    else end++
  }
  return {label,start,end}
}
