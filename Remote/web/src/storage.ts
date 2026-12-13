import type {Draft} from './data'
import type {Selection} from './Conversations'

const enc=new TextEncoder(),dec=new TextDecoder()
const lifetime=7*86400_000
const maxSize=64*1024*1024
const hex=(bytes:ArrayBuffer)=>Array.from(new Uint8Array(bytes),v=>v.toString(16).padStart(2,'0')).join('')
type Envelope={iv:Uint8Array<ArrayBuffer>,bytes:ArrayBuffer}
type ImageInfo={id:string,used:number,size:number}
type Saved=Omit<Draft,'files'>&{files:{name:string,type:string,lastModified:number}[]}

function transaction<T>(db:IDBDatabase,stores:string[],mode:IDBTransactionMode,
                        action:(tx:IDBTransaction)=>()=>T){
  return new Promise<T>((resolve,reject)=>{
    const tx=db.transaction(stores,mode,mode==='readwrite'&&stores.includes('drafts')?{durability:'strict'}:undefined)
    tx.onabort=()=>reject(tx.error)
    try{
      const read=action(tx)
      tx.oncomplete=()=>resolve(read())
    }catch(e){tx.abort();reject(e)}
  })
}

export class DeviceStorage{
  readonly id:string
  private key:CryptoKey
  private db?:Promise<IDBDatabase>
  private removed=false
  private writers=new Map<string,Promise<void>>()
  private savedFiles=new Map<string,File[]>()
  private epoch=0
  private constructor(id:string,key:CryptoKey){this.id=id;this.key=key}
  static async create(secret:CryptoKey){
    const derive=(purpose:string)=>crypto.subtle.sign('HMAC',secret,enc.encode('switchly.local.v1/'+purpose))
    const key=await crypto.subtle.importKey('raw',await derive('data'),'AES-GCM',false,['encrypt','decrypt'])
    return new DeviceStorage(hex(await derive('id')),key)
  }
  private get name(){return 'switchly-local-'+this.id}
  private open(){
    if(this.removed)throw Error('已解除配对')
    return this.db??=new Promise<IDBDatabase>((resolve,reject)=>{
      const op=indexedDB.open(this.name,1)
      op.onupgradeneeded=()=>{
        for(const store of ['drafts','files','images','usage'])op.result.createObjectStore(store)
      }
      op.onerror=()=>{this.db=undefined;reject(op.error)}
      op.onsuccess=()=>{
        const db=op.result
        db.onversionchange=()=>{this.removed=true;db.close()}
        db.onclose=()=>{this.db=undefined}
        resolve(db)
      }
    })
  }
  private async seal(id:string,data:Uint8Array<ArrayBuffer>):Promise<Envelope>{
    const iv=crypto.getRandomValues(new Uint8Array(12))
    const bytes=await crypto.subtle.encrypt({name:'AES-GCM',iv,additionalData:enc.encode(id)},this.key,data)
    return {iv,bytes}
  }
  private unseal(id:string,{iv,bytes}:Envelope){
    return crypto.subtle.decrypt({name:'AES-GCM',iv,additionalData:enc.encode(id)},this.key,bytes)
  }
  private async draftID(name:string){
    return hex(await crypto.subtle.digest('SHA-256',enc.encode(this.id+'/'+name)))
  }

  async rememberEditor(target?:Selection){
    const task=(this.writers.get('@editor')??Promise.resolve()).catch(()=>{}).then(async()=>{
      const data=target?await this.seal('@editor',enc.encode(JSON.stringify({
        id:target.id,cwd:target.cwd,project:target.project,title:target.title
      }))):undefined
      await transaction(await this.open(),['drafts'],'readwrite',tx=>{
        const store=tx.objectStore('drafts')
        if(data)store.put(data,'@editor')
        else store.delete('@editor')
        return ()=>{}
      })
    }).finally(()=>{if(this.writers.get('@editor')===task)this.writers.delete('@editor')})
    this.writers.set('@editor',task)
    return task
  }
  async lastEditor(){
    await this.writers.get('@editor')
    const meta=await transaction(await this.open(),['drafts'],'readonly',tx=>{
      const read=tx.objectStore('drafts').get('@editor')
      return ()=>read.result as Envelope|undefined
    })
    if(!meta)return
    const target:Selection=JSON.parse(dec.decode(await this.unseal('@editor',meta)))
    const name=target.id||'new:'+(target.cwd||'')
    const draft=await this.draft(name)
    if(draft&&(draft.text||draft.files.length||draft.tool))return {target,name,draft}
  }

  async draft(name:string):Promise<Draft|undefined>{
    await this.writers.get(name)
    const id=await this.draftID(name)
    const [meta,attachments]=await transaction(await this.open(),['drafts','files'],'readonly',tx=>{
      const header=tx.objectStore('drafts').get(id),files=tx.objectStore('files').get(id)
      return ()=>[header.result,files.result] as [Envelope|undefined,Envelope[]|undefined]
    })
    if(!meta)return
    const header:Saved=JSON.parse(dec.decode(await this.unseal(id,meta)))
    const files=await Promise.all(header.files.map(async(f,i)=>{
      const data=await this.unseal(id+'/'+i,attachments![i])
      return new File([data],f.name,{type:f.type,lastModified:f.lastModified})
    }))
    this.savedFiles.set(name,files)
    return {...header,files}
  }
  save(name:string,draft:Draft){
    const task=(this.writers.get(name)??Promise.resolve()).catch(()=>{}).then(async()=>{
      if(this.writers.get(name)!==task)return
      const id=await this.draftID(name)
      const {files,...rest}=draft
      const keep=!!(rest.text||files.length||rest.tool||rest.model)
      const meta=keep?await this.seal(id,enc.encode(JSON.stringify({...rest,
        files:files.map(({name,type,lastModified})=>({name,type,lastModified}))}))):undefined
      const prev=this.savedFiles.get(name)
      const changed=!prev||prev.length!==files.length||files.some((file,i)=>file!==prev[i])
      const data=changed?await Promise.all(files.map(async(f,i)=>
        this.seal(id+'/'+i,new Uint8Array(await f.arrayBuffer())))):undefined
      const write=async()=>transaction(await this.open(),['drafts','files'],'readwrite',tx=>{
        const headers=tx.objectStore('drafts'),attachments=tx.objectStore('files')
        if(meta)headers.put(meta,id)
        else headers.delete(id)
        if(data?.length)attachments.put(data,id)
        else if(!files.length)attachments.delete(id)
        return ()=>{}
      })
      try{await write()}catch(e){
        if(!(e instanceof DOMException&&e.name==='QuotaExceededError'))throw e
        await this.clearImages()
        await write()
      }
      if(files.length)this.savedFiles.set(name,files)
      else this.savedFiles.delete(name)
    }).finally(()=>{if(this.writers.get(name)===task)this.writers.delete(name)})
    this.writers.set(name,task)
    return task
  }

  async image(id:string){
    const payload=await transaction(await this.open(),['usage','images'],'readwrite',tx=>{
      const usage=tx.objectStore('usage'),images=tx.objectStore('images')
      const info=usage.get(id)
      let image:IDBRequest|undefined
      info.onsuccess=()=>{
        if(!info.result)return
        const now=Date.now()
        if(now-info.result.used>lifetime){usage.delete(id);images.delete(id);return}
        image=images.get(id)
        usage.put({...info.result,used:now},id)
      }
      return ()=>image?.result as Envelope|undefined
    })
    if(payload)return dec.decode(await this.unseal(id,payload))
  }
  async cacheImage(id:string,src:string){
    const epoch=this.epoch
    const payload=await this.seal(id,enc.encode(src))
    const db=await this.open()
    if(epoch!==this.epoch)return
    await transaction(db,['usage','images'],'readwrite',tx=>{
      const usage=tx.objectStore('usage'),images=tx.objectStore('images')
      const now=Date.now()
      const size=payload.bytes.byteLength
      const rows=usage.getAll()
      rows.onsuccess=()=>{
        let total=size,count=1
        for(const item of (rows.result as ImageInfo[]).sort((a,b)=>b.used-a.used)){
          if(item.id===id)continue
          if(now-item.used>lifetime||total+item.size>maxSize||count>=512){
            usage.delete(item.id);images.delete(item.id)
          }else{total+=item.size;count++}
        }
        usage.put({id,used:now,size},id)
        images.put(payload,id)
      }
      return ()=>{}
    })
  }
  async clearImages(){
    this.epoch++
    await transaction(await this.open(),['images','usage'],'readwrite',tx=>{
      tx.objectStore('images').clear()
      tx.objectStore('usage').clear()
      return ()=>{}
    })
  }
  async remove(){
    this.removed=true
    this.savedFiles.clear()
    const db=await this.db?.catch(()=>undefined)
    db?.close()
    await new Promise<void>((resolve,reject)=>{
      const op=indexedDB.deleteDatabase(this.name)
      op.onsuccess=()=>resolve()
      op.onerror=()=>reject(op.error)
    })
  }
}
