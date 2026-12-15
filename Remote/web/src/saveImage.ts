import {androidApp} from './Android'

let pending:{id:string,file:File}|undefined

// Only the native picker in this WebView can supply the one-use message port.
if(androidApp)window.addEventListener('message',event=>{
  const transfer=pending,port=event.ports[0]
  if(!transfer||event.source||!port||event.data!=='switchly:save/'+transfer.id)return
  pending=undefined
  let offset=0
  port.onmessage=()=>{
    const chunk=transfer.file.slice(offset,offset+192*1024)
    const reader=new FileReader()
    reader.onload=()=>{
      offset+=chunk.size
      port.postMessage(String(reader.result).split(',')[1])
      if(offset===transfer.file.size)port.close()
    }
    reader.onerror=()=>{port.postMessage('');port.close()}
    reader.readAsDataURL(chunk)
  }
})

export function saveImage(file:File,name:string){
  if(androidApp){
    const id=crypto.randomUUID()
    pending={id,file}
    window.setTimeout(()=>{if(pending?.id===id)pending=undefined},300000)
    location.assign('switchly://save-image/'+id+'?name='+encodeURIComponent(name)+'&size='+file.size)
    return
  }
  const a=document.createElement('a')
  a.href=URL.createObjectURL(file.slice(0,file.size,'application/octet-stream'))
  a.download=name
  document.body.append(a)
  a.click()
  a.remove()
  window.setTimeout(()=>URL.revokeObjectURL(a.href),30000)
}
