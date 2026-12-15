export type ImagePart={transfer:string,offset:number,part:string,total:number,mime:string}

export async function joinImage(first:ImagePart,read:(transfer:string,offset:number)=>Promise<ImagePart>){
  const {mime,total,transfer}=first
  const failed=()=>Error('图片传输中断，重新加载')
  if(!/^image\/(?:jpeg|png|webp|gif|svg\+xml)$/.test(mime)||!transfer||!Number.isSafeInteger(total)||total<=0||total>64*1024*1024)throw failed()
  const chunks:string[]=[]
  let offset=0,frame=first
  for(;;){
    if(frame?.transfer!==transfer||frame.total!==total||frame.mime!==mime||frame.offset!==offset||!frame.part)throw failed()
    const bytes=atob(frame.part).length
    if(!bytes||offset+bytes>total)throw failed()
    chunks.push(frame.part)
    offset+=bytes
    if(offset===total)return 'data:'+mime+';base64,'+chunks.join('')
    if(bytes%3)throw failed()
    frame=await read(transfer,offset)
  }
}
