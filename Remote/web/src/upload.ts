import {client} from './transport'

const handles=new WeakMap<File,{id:string,upload:string}>()
const chunkSize=512*1024
async function contents(blob:Blob){
  const bytes=new Uint8Array(await blob.arrayBuffer())
  let text=''
  for(let i=0;i<bytes.length;i+=8192)text+=String.fromCharCode(...bytes.subarray(i,i+8192))
  return btoa(text)
}

export async function uploadFiles(files:File[],progress:(percent:number)=>void,signal:AbortSignal){
  if(!files.length)return {}
  const total=files.reduce((n,f)=>n+f.size,0),device=client.local?.id||''
  const uploads:string[]=[]
  let done=0
  progress(0)
  for(const file of files){
    signal.throwIfAborted()
    const pending=handles.get(file)
    let upload=pending?.id===device?pending.upload:undefined
    let offset=upload?(await client.request('uploadOffset',{upload})).offset:-1
    if(!upload||offset<0){
      const response=await client.request('uploadBegin',{name:file.name,size:file.size})
      if(!response.upload)throw Error('请先更新 Mac 上的 Switchly')
      upload=String(response.upload)
      handles.set(file,{id:device,upload})
      offset=0
    }
    while(offset<file.size){
      signal.throwIfAborted()
      const next=Math.min(offset+chunkSize,file.size)
      const data=await contents(file.slice(offset,next))
      const ack=await client.request('uploadChunk',{upload,offset,data})
      if(ack.offset!==next)throw Error('上传进度有变化，请重试')
      offset=ack.offset
      progress(Math.floor((done+next)*100/total))
    }
    done+=file.size
    uploads.push(upload)
  }
  signal.throwIfAborted()
  return {uploads}
}
