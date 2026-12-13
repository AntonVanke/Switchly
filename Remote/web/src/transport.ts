import {DeviceStorage} from './storage.ts'
import type {History,Thread} from './data.ts'

type Message = Record<string, any>
type Status = 'unpaired'|'connecting'|'offline'|'waiting'|'online'|'duplicate'|'error'
type Pending = {resolve:(value:any)=>void;reject:(reason:Error)=>void;timer:number}
const enc = new TextEncoder(), dec = new TextDecoder()
function concat(...chunks:Uint8Array[]) {
  const bytes = new Uint8Array(chunks.reduce((sum,c)=>sum+c.length,0))
  let offset = 0
  for (const c of chunks) { bytes.set(c,offset);offset+=c.length }
  return bytes
}
function sign(secret:CryptoKey, tag:number, ...body:Uint8Array[]) {
  return crypto.subtle.sign('HMAC',secret,concat(Uint8Array.of(tag),...body))
}
function iv(seq:number) {
  const bytes = new Uint8Array(12)
  new DataView(bytes.buffer).setBigUint64(4,BigInt(seq))
  return bytes
}
async function keyStore(value?:CryptoKey|null):Promise<CryptoKey|null> {
  const db=await new Promise<IDBDatabase>((resolve,reject)=>{
    const open=indexedDB.open('switchly-device',1)
    open.onupgradeneeded=()=>open.result.createObjectStore('pairing')
    open.onsuccess=()=>resolve(open.result)
    open.onerror=()=>reject(open.error)
  })
  try {
    return await new Promise<CryptoKey|null>((resolve,reject)=>{
      const txn=db.transaction('pairing',value===undefined?'readonly':'readwrite')
      const store=txn.objectStore('pairing')
      const op=value===undefined?store.get('key'):value?store.put(value,'key'):store.delete('key')
      txn.oncomplete=()=>resolve(value===undefined?op.result??null:value)
      txn.onabort=()=>reject(txn.error)
    })
  } finally { db.close() }
}

class Session {
  sendKey?:CryptoKey
  receiveKey?:CryptoKey
  sent=0
  received=0
  sending=Promise.resolve()
  async handshake(secret:CryptoKey,hello:Uint8Array){
    if(hello.length!==65||hello[0]!==1||!await crypto.subtle.verify('HMAC',secret,hello.slice(33),hello.slice(0,33)))throw new Error()
    const mac=hello.slice(1,33), phone=crypto.getRandomValues(new Uint8Array(32))
    const make=async (tag:number,usage:KeyUsage)=>crypto.subtle.importKey('raw',await sign(secret,tag,mac,phone),'AES-GCM',false,[usage])
    this.sendKey=await make(3,'encrypt')
    this.receiveKey=await make(4,'decrypt')
    return concat(Uint8Array.of(2),phone,new Uint8Array(await sign(secret,2,mac,phone)))
  }
  async decrypt(frame:Uint8Array){
    const clear=await crypto.subtle.decrypt({name:'AES-GCM',iv:iv(++this.received)},this.receiveKey!,frame.slice())
    return JSON.parse(dec.decode(clear))
  }
  encrypt(bytes:Uint8Array){
    return crypto.subtle.encrypt({name:'AES-GCM',iv:iv(++this.sent)},this.sendKey!,bytes.slice())
  }
}

type Recent={savedAt:number,threads:Thread[],pages:Record<string,History>}
const snapshotLifetime=30*60*1000
export const localLifetime=7*86400_000
export function cachedHistory(page:History,cachedAt:number):History{
  const {state,project,model,depth,fast,startedAt,durationMs}=page
  const items=page.items.map(({requestId,decisions,streaming,...item})=>item)
  return {items,state,project,model,depth,fast,startedAt,durationMs,cachedAt}
}

export async function openRecent(secret:CryptoKey,channel:string,data:string):Promise<Recent|undefined>{
  if(typeof data!=='string'||data.length>2*1024*1024)return
  const bytes=Uint8Array.from(atob(data),v=>v.charCodeAt(0))
  const key=await crypto.subtle.importKey('raw',await sign(secret,5),'AES-GCM',false,['decrypt'])
  const clear=await crypto.subtle.decrypt({name:'AES-GCM',iv:bytes.slice(0,12),
    additionalData:enc.encode('switchly.snapshot.v1/'+channel)},key,bytes.slice(12))
  const result=JSON.parse(dec.decode(clear))
  const savedAt=result.savedAt,age=Date.now()-savedAt
  if(result.version!==1||!Number.isSafeInteger(savedAt)||age < -60000||age>=snapshotLifetime)return
  const pages:Record<string,History>=Object.create(null)
  for(const [id,page] of Object.entries(result.pages) as [string,History][]){
    pages[id]=cachedHistory(page,savedAt)
  }
  const threads:Thread[]=result.threads.map((row:Thread)=>
    ({...row,cachedAt:savedAt,snippet:row.snippet||pages[row.id]?.items.at(-1)?.text?.slice(-90)}))
  return {savedAt,pages,threads}
}

class RemoteClient {
  status:Status='unpaired'
  local?:DeviceStorage
  recent?:Recent
  private expire?:number
  private readonly resumeID=Array.from(crypto.getRandomValues(new Uint8Array(32)),x=>x.toString(16).padStart(2,'0')).join('')
  noteLocalIndex(rows:Thread[],savedAt:number,local:DeviceStorage){
    if(this.local!==local||(this.recent?.savedAt??0)>=savedAt)return
    this.updateRecent({savedAt,pages:{},threads:rows.map(t=>({...t,cachedAt:savedAt}))})
  }
  private updateRecent(recent?:Recent){
    clearTimeout(this.expire)
    this.recent=recent
    if(recent)this.expire=window.setTimeout(()=>this.updateRecent(),recent.savedAt+localLifetime-Date.now())
    this.emit({event:'recent'})
  }
  private ws?:WebSocket
  private active?:Session
  private generation=0
  private retry=0
  private wake?:number
  private heartbeat?:number
  private lastReceived=0
  private probing?:Session
  private listeners=new Set<(event:Message)=>void>()
  private waiting=new Map<string,Pending>()
  subscribe(fn:(event:Message)=>void){this.listeners.add(fn);return ()=>{this.listeners.delete(fn)}}
  private emit(e:Message){for(const fn of this.listeners)fn(e)}
  private set(s:Status){this.status=s;this.emit({event:'connection',status:s})}
  private invalidate(){
    this.active=undefined
    this.probing=undefined
    for(const p of this.waiting.values()){clearTimeout(p.timer);p.reject(new Error('连接已断开，请核对最新进度'))}
    this.waiting.clear()
  }
  disconnect(){
    this.generation++
    clearTimeout(this.wake);clearInterval(this.heartbeat)
    this.invalidate()
    this.ws?.close();this.ws=undefined
    this.set('offline')
  }
  async unpair(){
    this.disconnect()
    const local=this.local
    this.local=undefined
    this.updateRecent()
    await keyStore(null)
    await local?.remove().catch(()=>{})
    if(navigator.userAgent.includes('SwitchlyAndroid/'))location.assign('switchly://unpaired')
    this.set('unpaired')
  }
  resume(background=false){
    if(document.hidden&&!background)return
    if(this.status==='offline'||this.status==='duplicate'||(this.status==='waiting'&&Date.now()-this.lastReceived>30000)){
      void this.connect()
    }else if(this.status==='online'&&Date.now()-this.lastReceived>3000)this.probe()
  }
  private probe(){
    const s=this.active
    if(!s||this.probing||(this.ws?.bufferedAmount||0)>128*1024)return
    this.probing=s
    const start=Date.now()
    const transferring=this.waiting.size>0
    void this.request('ping',{},transferring?28000:9000).catch(()=>{
      if(this.active===s&&this.lastReceived<=start)void this.connect()
    }).finally(()=>{if(this.probing===s)this.probing=undefined})
  }
  async pair(link:string){
    const raw=link.trim()
    if(!raw.startsWith('#')&&raw.includes('://')&&new URL(raw).origin!==location.origin)throw new Error('配对地址与当前域名不同')
    const match=raw.match(/(?:^|#pair=)([a-fA-F0-9]{64})$/)
    if(!match)throw new Error('请粘贴 Mac 上的配对链接')
    const bytes=Uint8Array.from(match[1].match(/../g)!,s=>parseInt(s,16))
    const secret=await crypto.subtle.importKey('raw',bytes,{name:'HMAC',hash:'SHA-256'},false,['verify','sign'])
    bytes.fill(0)
    this.disconnect()
    const previous=await keyStore()
    const local=await DeviceStorage.create(secret)
    const old=this.local??(previous?await DeviceStorage.create(previous):undefined)
    if(old&&local.id!==old.id){this.updateRecent();await old.remove().catch(()=>{})}
    this.local=local
    await keyStore(secret)
    await this.connect()
  }
  async connect(){
    const fragment=location.hash
    if(fragment.startsWith('#pair=')){
      history.replaceState(null,'',location.pathname+location.search)
      try{await this.pair(fragment)}catch{this.set('error')}
      return
    }
    this.disconnect()
    const epoch=this.generation
    this.set('connecting')
    try{
      const secret=await keyStore()
      if(epoch!==this.generation)return
      if(!secret){this.local=undefined;this.updateRecent();this.set('unpaired');return}
      const local=await DeviceStorage.create(secret)
      if(epoch!==this.generation)return
      if(this.local?.id!==local.id){this.updateRecent();this.local=local}
      if(!this.recent)void this.local.recentThreads().then(saved=>{
        if(!saved||epoch!==this.generation||this.status==='online'||(this.recent?.savedAt??0)>=saved.savedAt)return
        this.updateRecent({savedAt:saved.savedAt,pages:{},threads:saved.value.map(t=>({...t,cachedAt:saved.savedAt}))})
      }).catch(()=>{})
      const channel=Array.from(new Uint8Array(await sign(secret,0)),x=>x.toString(16).padStart(2,'0')).join('')
      if(epoch!==this.generation)return
      const socket=new WebSocket((location.protocol==='https:'?'wss://':'ws://')+location.host+'/ws')
      this.ws=socket;socket.binaryType='arraybuffer'
      const valid=()=>epoch===this.generation&&this.ws===socket
      const timeout=window.setTimeout(()=>{if(valid()&&this.status==='connecting')void this.connect()},12000)
      socket.onopen=()=>{if(valid())socket.send(JSON.stringify({role:'phone',channel,snapshots:1,resume:this.resumeID}))}
      let receiving=Promise.resolve()
      const receive=async(data:string|ArrayBuffer)=>{
        if(!valid())return
        if(typeof data==='string'){
          const msg=JSON.parse(data)
          if(msg.type==='snapshot'){
            const page=await openRecent(secret,channel,msg.data).catch(()=>undefined)
            if(page&&valid()&&this.status!=='online'){
              if(page.savedAt>(this.recent?.savedAt??0))this.updateRecent(page)
              void this.local?.remember('@threads',page.threads,page.savedAt).catch(()=>{})
              for(const [id,value] of Object.entries(page.pages)){
                void this.local?.remember(id,value,page.savedAt,true).catch(()=>{})
              }
            }
            return
          }
          if(msg.type!=='peer')return
          this.lastReceived=Date.now()
          this.retry=0
          clearTimeout(timeout);clearInterval(this.heartbeat);this.invalidate()
          this.set('waiting')
          if(msg.online){
            const s=new Session()
            this.active=s
            this.heartbeat=window.setInterval(()=>{
              if(!valid()||this.active!==s)return
              if(this.status!=='online'){void this.connect();return}
              if(Date.now()-this.lastReceived>10000)this.probe()
            },12000)
          }
          return
        }
        const s=this.active
        if(!s)return
        const frame=new Uint8Array(data)
        if(!s.receiveKey){
          const answer=await s.handshake(secret,frame)
          if(valid()&&this.active===s)socket.send(answer)
          return
        }
        const result=await s.decrypt(frame)
        if(!valid()||this.active!==s)return
        this.lastReceived=Date.now()
        if(result.event==='ready'){this.retry=0;this.set('online')}
        else if(result.event)this.emit(result)
        else {
          const p=this.waiting.get(result.id);if(!p)return
          this.waiting.delete(result.id);clearTimeout(p.timer)
          if(result.error)p.reject(new Error(result.error))
          else p.resolve(result.result)
        }
      }
      socket.onmessage=({data})=>{
        receiving=receiving.then(()=>receive(data)).catch(()=>{if(valid())socket.close()})
      }
      socket.onclose=async ev=>{
        clearTimeout(timeout)
        await receiving
        if(!valid())return
        this.ws=undefined;this.invalidate();clearInterval(this.heartbeat)
        this.set(ev.code===4009?'duplicate':'offline')
        this.wake=window.setTimeout(()=>void this.connect(),Math.min(10000,500*2**this.retry++)+Math.random()*300)
      }
    }catch{if(epoch===this.generation)this.set('error')}
  }
  request(method:string,params:Record<string,unknown>={},timeout=45000):Promise<any>{
    const socket=this.ws,s=this.active
    if(!socket||!s?.sendKey||this.status!=='online')return Promise.reject(new Error('Mac 未连接'))
    const id=crypto.randomUUID(), bytes=enc.encode(JSON.stringify({id,method,params}))
    if(bytes.length>16*1024*1024-16)return Promise.reject(new Error('附件过大，请分批发送'))
    return new Promise((resolve,reject)=>{
      const timer=window.setTimeout(()=>{
        this.waiting.delete(id);reject(new Error('未收到回复，请核对最新进度'))
      },timeout)
      this.waiting.set(id,{resolve,reject,timer})
      s.sending=s.sending.then(async()=>{
        if(this.active!==s||!this.waiting.has(id))return
        const msg=await s.encrypt(bytes)
        if(this.active===s)socket.send(msg)
      }).catch(()=>socket.close())
    })
  }
}
export const client=new RemoteClient()
