import type {DeviceStorage} from './storage'
import type {Item} from './data'

// Keep the original phone Files briefly while the Mac prepares the history thumbnails.
// The receipt UUID is the only link. A name or matching caption is insufficient.
type Photos={thread:string,files:File[],size:number,timer:number}
const devices=new WeakMap<DeviceStorage,Map<string,Photos>>()
const maxBytes=32*1024*1024

export function keepPhotos(device:DeviceStorage|undefined,thread:string,id:string,files:File[]){
  if(!device||!thread||!id||!files.length||!files.every(f=>/^image\/(jpeg|png|webp|gif)$/i.test(f.type)))return
  const size=files.reduce((n,f)=>n+f.size,0)
  if(size>maxBytes)return
  const recent=devices.get(device)??new Map<string,Photos>()
  devices.set(device,recent)
  clearTimeout(recent.get(id)?.timer)
  recent.delete(id)
  const timer=window.setTimeout(()=>recent.delete(id),120000)
  recent.set(id,{thread,files,size,timer})
  let total=0,count=0
  for(const [key,entry] of [...recent].reverse()){
    if(total+entry.size>maxBytes||count>=8){clearTimeout(entry.timer);recent.delete(key)}
    else {total+=entry.size;count++}
  }
}

export function recentPhotos(device:DeviceStorage|undefined,thread:string,item:Item){
  if(!device||item.kind!=='user'||!item.clientMessageId||!item.attachments?.length)return
  const entry=devices.get(device)?.get(item.clientMessageId)
  if(entry?.thread===thread&&entry.files.length===item.attachments.length&&item.attachments.every(a=>a.resource))return entry.files
}
