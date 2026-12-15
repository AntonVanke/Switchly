import type {Draft,History,Thread} from './data'
import {joinHistory,joinIndex} from './history.ts'
import type {Selection} from './Conversations'
import {packDraft,unpackDraft} from './sendMode.ts'

export function editorKey(target?:Pick<Selection,'id'|'cwd'|'projectId'>){
  return target?.id||(target?.projectId?'new:project:'+target.projectId:'new:'+(target?.cwd||''))
}

const enc=new TextEncoder(),dec=new TextDecoder()
const historyLimit=128*1024*1024
const maxSize=384*1024*1024
const chunkSize=1024*1024
type Manifest={revision:string,parts:number[]}
type CacheRecord<T>={value:T,savedAt:number}
const hex=(bytes:ArrayBuffer)=>Array.from(new Uint8Array(bytes),v=>v.toString(16).padStart(2,'0')).join('')
type Envelope={iv:Uint8Array<ArrayBuffer>,bytes:ArrayBuffer}
type ImageInfo={id:string,used:number,size:number}
type Saved=Omit<ReturnType<typeof packDraft>,'files'>&{sender?:string,files:{name:string,type:string,lastModified:number}[]}
export type LocalVault={id:string,key:CryptoKey}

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
  readonly vault:LocalVault
  private db?:Promise<IDBDatabase>
  private removed=false
  private writers=new Map<string,Promise<void>>()
  private savedFiles=new Map<string,File[]>()
  private epoch=0
  private constructor(id:string,vault:LocalVault){this.id=id;this.vault=vault}
  static async create(secret:CryptoKey,vault?:LocalVault){
    const derive=(purpose:string)=>crypto.subtle.sign('HMAC',secret,enc.encode('switchly.local.v1/'+purpose))
    const id=hex(await derive('id'))
    if(vault)return new DeviceStorage(id,vault)
    const key=await crypto.subtle.importKey('raw',await derive('data'),'AES-GCM',false,['encrypt','decrypt'])
    return new DeviceStorage(id,{id,key})
  }
  private get key(){return this.vault.key}
  private get name(){return 'switchly-local-'+this.vault.id}
  async finishWrites(name?:string){
    if(name===undefined){await Promise.all(this.writers.values());return}
    // A newer edit can replace a queued write before it starts.
    while(this.writers.has(name))await this.writers.get(name)
  }
  private open(){
    if(this.removed)throw Error('已解除配对')
    return this.db??=new Promise<IDBDatabase>((resolve,reject)=>{
      const op=indexedDB.open(this.name,2)
      op.onupgradeneeded=()=>{
        for(const store of ['drafts','files','images','usage','chunks','recent','activity']){
          if(!op.result.objectStoreNames.contains(store))op.result.createObjectStore(store)
        }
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
    return hex(await crypto.subtle.digest('SHA-256',enc.encode(this.vault.id+'/'+name)))
  }

  async rememberEditor(target?:Selection){
    const task=(this.writers.get('@editor')??Promise.resolve()).catch(()=>{}).then(async()=>{
      const data=target?await this.seal('@editor',enc.encode(JSON.stringify({
        id:target.id,cwd:target.cwd,projectId:target.projectId,project:target.project,title:target.title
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
    const name=editorKey(target)
    const draft=await this.draft(name)
    if(draft&&(draft.text||draft.files.length||draft.tool||draft.plan||draft.replies||draft.outgoing))return {target,name,draft}
  }

  async draft(name:string):Promise<Draft|undefined>{
    await this.writers.get(name)
    const id=await this.draftID(name)
    const [meta,attachments]=await transaction(await this.open(),['drafts','files'],'readonly',tx=>{
      const header=tx.objectStore('drafts').get(id),files=tx.objectStore('files').get(id)
      return ()=>[header.result,files.result] as [Envelope|undefined,Manifest|Envelope[]|undefined]
    })
    if(!meta)return
    const {sender,...header}:Saved=JSON.parse(dec.decode(await this.unseal(id,meta)))
    if(header.outgoing&&(sender??this.vault.id)!==this.id){
      Object.assign(header.outgoing,{relinked:true,state:'uncertain',issue:'重新配对前发送的消息，请先核对原对话'})
    }
    const files:File[]=[]
    for(const [i,f] of header.files.entries()){
      const parts:BlobPart[]=[]
      if(!attachments)throw Error('附件已失效')
      if(Array.isArray(attachments))parts.push(await this.unseal(id+'/'+i,attachments[i]))
      else{
        for(let p=0;p<attachments.parts[i];p++){
          const key=id+'/'+attachments.revision+'/'+i+'/'+p
          const chunk=await transaction(await this.open(),['chunks'],'readonly',tx=>{
            const op=tx.objectStore('chunks').get(key)
            return ()=>op.result as Envelope
          })
          parts.push(new Blob([await this.unseal(key,chunk)]))
        }
      }
      files.push(new File(parts,f.name,{type:f.type,lastModified:f.lastModified}))
    }
    this.savedFiles.set(name,files)
    return unpackDraft({...header,files})
  }
  save(name:string,draft:Draft){
    const task=(this.writers.get(name)??Promise.resolve()).catch(()=>{}).then(async()=>{
      if(this.writers.get(name)!==task)return
      const id=await this.draftID(name)
      const {files,...rest}=packDraft(draft)
      const keep=!!(rest.text||files.length||rest.tool||rest.model||rest.plan||rest.replies||rest.outgoing)
      const meta=keep?await this.seal(id,enc.encode(JSON.stringify({...rest,sender:rest.outgoing?this.id:undefined,
        files:files.map(({name,type,lastModified})=>({name,type,lastModified}))}))):undefined
      const prev=this.savedFiles.get(name)
      const changed=!prev||prev.length!==files.length||files.some((file,i)=>file!==prev[i])
      const db=await this.open()
      const range=(revision:string)=>IDBKeyRange.bound(id+'/'+revision+'/',id+'/'+revision+'/\uffff')
      const write=async()=>{
        const revision=crypto.randomUUID()
        const parts:number[]=[]
        try{
          if(changed)for(const [i,file] of files.entries()){
            parts.push(Math.ceil(file.size/chunkSize))
            for(let p=0;p<parts[i];p++){
              const key=id+'/'+revision+'/'+i+'/'+p
              const bytes=await file.slice(p*chunkSize,(p+1)*chunkSize).arrayBuffer()
              const payload=await this.seal(key,new Uint8Array(bytes))
              await transaction(db,['chunks'],'readwrite',tx=>{
                tx.objectStore('chunks').put(payload,key)
                return ()=>{}
              })
            }
          }
          await transaction(db,['drafts','files','chunks'],'readwrite',tx=>{
            const headers=tx.objectStore('drafts'),attachments=tx.objectStore('files')
            if(meta)headers.put(meta,id)
            else headers.delete(id)
            if(changed||!files.length){
              const old=attachments.get(id)
              old.onsuccess=()=>{
                if(old.result?.revision)tx.objectStore('chunks').delete(range(old.result.revision))
              }
              if(files.length)attachments.put({revision,parts},id)
              else attachments.delete(id)
            }
            return ()=>{}
          })
        }catch(error){
          await transaction(db,['chunks'],'readwrite',tx=>{
            tx.objectStore('chunks').delete(range(revision))
            return ()=>{}
          }).catch(()=>{})
          throw error
        }
      }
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

  private async readRecent<T>(name:string){
    const id=await this.draftID('recent/'+name)
    const data=await transaction(await this.open(),['recent'],'readonly',tx=>{
      const op=tx.objectStore('recent').get(id)
      return ()=>op.result as Envelope|undefined
    })
    if(!data)return
    const entry:CacheRecord<T>=JSON.parse(dec.decode(await this.unseal(id,data)))
    return entry
  }
  async recentThreads(){
    await this.writers.get('recent/@threads')
    return this.readRecent<Thread[]>('@threads')
  }
  async recentPage(id:string){
    await this.writers.get('recent/'+id)
    return this.readRecent<History>(id)
  }
  async detail(thread:string,key:string){
    return (await this.readRecent<string>('detail/'+thread+'/'+key))?.value
  }
  rememberDetail(thread:string,key:string,text:string){
    return this.remember('detail/'+thread+'/'+key,text)
  }
  remember(name:string,value:History|Thread[]|string,savedAt=Date.now(),partial=false){
    const key='recent/'+name
    const task=(this.writers.get(key)??Promise.resolve()).catch(()=>{}).then(async()=>{
      const id=await this.draftID(key)
      if(partial&&typeof value!=='string'){
        if(Array.isArray(value)){
          const prior=await this.readRecent<Thread[]>(name)
          if(prior&&prior.savedAt>=savedAt)return
          if(prior)value=joinIndex(prior.value,value)
        }else{
          const prior=await this.readRecent<History>(name)
          if(prior&&prior.savedAt>=savedAt)return
          if(prior)value=joinHistory(prior.value,value,true)
        }
      }
      const bytes=enc.encode(JSON.stringify({savedAt,value}))
      const payload=await this.seal(id,bytes)
      const size=payload.bytes.byteLength
      if(size>historyLimit)return
      const index=await this.draftID('recent/@threads')
      await transaction(await this.open(),['recent','activity'],'readwrite',tx=>{
        const activity=tx.objectStore('activity'),pages=tx.objectStore('recent')
        const rows=activity.getAll()
        rows.onsuccess=()=>{
          const entries=rows.result as ImageInfo[]
          if(entries.some(e=>e.id===id&&e.used>savedAt))return
          let total=size+(id===index?0:entries.find(e=>e.id===index)?.size??0)
          for(const item of entries.sort((a,b)=>b.used-a.used)){
            if(item.id===id||item.id===index)continue
            if(total+item.size>historyLimit){
              activity.delete(item.id);pages.delete(item.id)
            }else total+=item.size
          }
          pages.put(payload,id)
          activity.put({id,used:savedAt,size},id)
        }
        return ()=>{}
      })
    }).finally(()=>{if(this.writers.get(key)===task)this.writers.delete(key)})
    this.writers.set(key,task)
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
          if(total+item.size>maxSize||count>=2048){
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
