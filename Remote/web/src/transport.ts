import {joinIndex,archivedItem,settledState} from './history.ts'
import {DeviceStorage,type LocalVault} from './storage.ts'
import type {History,Thread} from './data.ts'

type Message = Record<string, any>
type Status = 'unpaired'|'connecting'|'offline'|'waiting'|'online'|'duplicate'|'error'
type Pending = {resolve:(value:any)=>void;reject:(reason:Error)=>void;timer:number;read:boolean}
export class DeliveryUncertain extends Error {
  readonly fromMac:boolean
  constructor(message:string,fromMac=false){super(message);this.fromMac=fromMac}
}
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
type Pairing={secret:CryptoKey,vault?:LocalVault}
async function keyStore(value?:Pairing|null):Promise<Pairing|null> {
  const db=await new Promise<IDBDatabase>((resolve,reject)=>{
    const open=indexedDB.open('switchly-device',1)
    open.onupgradeneeded=()=>open.result.createObjectStore('pairing')
    open.onsuccess=()=>resolve(open.result)
    open.onerror=()=>reject(open.error)
  })
  try {
    return await new Promise<Pairing|null>((resolve,reject)=>{
      const txn=db.transaction('pairing',value===undefined?'readonly':'readwrite',{durability:'strict'})
      const store=txn.objectStore('pairing')
      const op=value===undefined?store.get('key'):value?store.put(value.vault?value:value.secret,'key'):store.delete('key')
      txn.oncomplete=()=>{
        if(value!==undefined){resolve(value);return}
        const saved=op.result as CryptoKey|Pairing|undefined
        resolve(!saved?null:'secret' in saved?saved:{secret:saved})
      }
      txn.onabort=()=>reject(txn.error)
    })
  } finally { db.close() }
}

async function pairingKey(link:string,relink=false){
  const raw=link.trim()
  let fragment=raw
  if(raw.includes('://')){
    const url=new URL(raw)
    if(url.origin!==location.origin||url.pathname!=='/'||url.search||url.username||url.password)
      throw Error('请使用当前中继地址的配对链接')
    fragment=url.hash
  }
  const match=fragment.match(relink?/^#relink=([a-fA-F0-9]{64})$/:/^(?:#pair=)?([a-fA-F0-9]{64})$/)
  if(!match)throw Error(relink?'请使用 Mac 上原设备的「重新配对」链接':'请粘贴 Mac 上的配对链接')
  const bytes=Uint8Array.from(match[1].match(/../g)!,s=>parseInt(s,16))
  const secret=await crypto.subtle.importKey('raw',bytes,{name:'HMAC',hash:'SHA-256'},false,['verify','sign'])
  bytes.fill(0)
  return secret
}
async function relayChannel(secret:CryptoKey){
  return Array.from(new Uint8Array(await sign(secret,0)),x=>x.toString(16).padStart(2,'0')).join('')
}
const relayURL=()=>(location.protocol==='https:'?'wss://':'ws://')+location.host+'/ws'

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

// A replacement code is committed only after the Mac has authenticated and saved it.
async function verifyRelink(secret:CryptoKey,resume:string,signal:AbortSignal){
  const channel=await relayChannel(secret)
  signal.throwIfAborted()
  await new Promise<void>((resolve,reject)=>{
    const socket=new WebSocket(relayURL())
    socket.binaryType='arraybuffer'
    const finish=(error?:Error)=>{
      clearTimeout(timer)
      signal.removeEventListener('abort',abort)
      socket.onclose=null
      socket.onmessage=null
      socket.close()
      if(error)reject(error)
      else resolve()
    }
    const abort=()=>finish(signal.reason)
    const fail=()=>finish(Error('未能验证 Mac，请确认重新配对码仍然有效'))
    const timer=window.setTimeout(fail,15000)
    signal.addEventListener('abort',abort,{once:true})
    socket.onclose=fail
    socket.onopen=()=>socket.send(JSON.stringify({role:'phone',channel,resume}))
    const session=new Session()
    let chain=Promise.resolve()
    socket.onmessage=({data})=>{
      if(typeof data==='string')return
      chain=chain.then(async()=>{
        const frame=new Uint8Array(data)
        if(!session.receiveKey)socket.send(await session.handshake(secret,frame))
        else if((await session.decrypt(frame)).event==='ready')finish()
        else fail()
      }).catch(fail)
    }
  })
}

type Recent={savedAt:number,threads:Thread[],pages:Record<string,History>}
const snapshotLifetime=30*60*1000
export function cachedHistory(page:History,cachedAt:number):History{
  const {state,project,model,depth,fast,startedAt,durationMs,cursor,gaps,modelBusy}=page
  const items=page.items.map(archivedItem)
  return {items,state:settledState(state,durationMs),project,model,depth,fast,startedAt,durationMs,cachedAt,cursor,gaps,modelBusy,lastTurnId:page.lastTurnId??page.turnId}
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
  desktopOnly=false
  local?:DeviceStorage
  recent?:Recent
  private readonly resumeID=Array.from(crypto.getRandomValues(new Uint8Array(32)),x=>x.toString(16).padStart(2,'0')).join('')
  noteLocalIndex(rows:Thread[],savedAt:number,local:DeviceStorage){
    if(this.local!==local||(this.recent?.savedAt??0)>=savedAt)return
    this.updateRecent({savedAt,pages:{},threads:rows.map(t=>({...t,cachedAt:savedAt}))})
  }
  private updateRecent(recent?:Recent){
    this.recent=recent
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
    this.desktopOnly=false
    this.active=undefined
    this.probing=undefined
    for(const p of this.waiting.values()){
      clearTimeout(p.timer)
      p.reject(p.read?new Error('正在重新连接 Mac'):new DeliveryUncertain('连接已断开，请核对最新进度'))
    }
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
    const transferring=Array.from(this.waiting.values()).some(p=>!p.read)
    void this.request('ping',{},transferring?28000:9000).catch(()=>{
      if(this.active===s&&this.lastReceived<=start)void this.connect()
    }).finally(()=>{if(this.probing===s)this.probing=undefined})
  }
  async pair(link:string){
    const secret=await pairingKey(link)
    const previous=await keyStore()
    const local=await DeviceStorage.create(secret,previous?.vault)
    const old=this.local??(previous?await DeviceStorage.create(previous.secret,previous.vault):undefined)
    if(old&&local.id!==old.id)throw Error('已配对，请在原设备上选择「重新配对」')
    this.disconnect()
    await keyStore({secret,vault:previous?.vault})
    this.local=local
    await this.connect()
  }
  async relink(link:string,signal:AbortSignal){
    const old=this.local
    const secret=await pairingKey(link,true)
    if(!old)throw Error('请先连接原设备所在的中继')
    await old.finishWrites()
    await verifyRelink(secret,this.resumeID,signal)
    signal.throwIfAborted()
    if(this.local!==old)throw Error('设备已变更，请重新扫码')
    await keyStore({secret,vault:old.vault})
    await this.connect()
  }
  async connect(){
    const fragment=location.hash
    if(fragment.startsWith('#pair=')||fragment.startsWith('#relink=')){
      history.replaceState(history.state,'',location.pathname+location.search)
      if(fragment.startsWith('#relink='))this.emit({event:'relink',link:fragment})
      else {
        try{await this.pair(fragment);return}
        catch{this.emit({event:'relink',link:''})}
      }
    }
    this.disconnect()
    const epoch=this.generation
    this.set('connecting')
    try{
      const paired=await keyStore()
      if(epoch!==this.generation)return
      if(!paired){this.local=undefined;this.updateRecent();this.set('unpaired');return}
      const {secret,vault}=paired
      const local=await DeviceStorage.create(secret,vault)
      if(epoch!==this.generation)return
      if(this.local?.id!==local.id){this.updateRecent();this.local=local}
      if(!this.recent){
        const saved=await this.local.recentThreads().catch(()=>undefined)
        if(epoch!==this.generation)return
        if(saved)this.updateRecent({savedAt:saved.savedAt,pages:{},threads:saved.value.map(t=>({...t,cachedAt:t.cachedAt||saved.savedAt}))})
      }
      const channel=await relayChannel(secret)
      if(epoch!==this.generation)return
      const socket=new WebSocket(relayURL())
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
              if(page.savedAt>(this.recent?.savedAt??0)){
                this.updateRecent({...page,threads:joinIndex(this.recent?.threads??[],page.threads)})
              }
              void this.local?.remember('@threads',page.threads,page.savedAt,true).catch(()=>{})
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
        if(result.event==='ready'){this.desktopOnly=result.desktopOnly===true;this.retry=0;this.set('online')}
        else if(result.event)this.emit(result)
        else {
          const p=this.waiting.get(result.id);if(!p)return
          this.waiting.delete(result.id);clearTimeout(p.timer)
          if(result.error)p.reject(result.uncertain?new DeliveryUncertain(result.error,true):new Error(result.error))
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
  request(method:string,params:Record<string,unknown>={},timeout?:number):Promise<any>{
    const socket=this.ws,s=this.active
    if(!socket||!s?.sendKey||this.status!=='online')return Promise.reject(new Error('Mac 未连接'))
    if(!this.desktopOnly&&!['ping','device','accounts','accessibility','sendStatus','unlink'].includes(method)){
      return Promise.reject(new Error('请先将 Mac 上的 Switchly 更新至 0.30.0 或更高版本'))
    }
    const id=crypto.randomUUID(), bytes=enc.encode(JSON.stringify({id,method,params}))
    if(bytes.length>16*1024*1024-16)return Promise.reject(new Error('附件过大，请分批发送'))
    return new Promise((resolve,reject)=>{
      const read=method==='handoff.current'||method==='projects'||method==='sessionUsage'||method==='thread'||method==='threads'||method==='threadActions'||method==='options'||method==='sendStatus'||method==='answerStatus'||method==='resource'
      const start=Date.now()
      const timer=window.setTimeout(()=>{
        this.waiting.delete(id)
        if(read){
          if(this.active===s&&this.lastReceived<=start)this.probe()
          reject(new Error(method==='resource'?'内容加载超时':method==='sessionUsage'?'会话用量同步超时':method==='threads'?'对话列表同步超时':method==='options'?'读取模型和工具超时':'对话同步超时'))
        }else reject(new DeliveryUncertain('未收到回复，请核对最新进度'))
      },timeout??(method==='threads'?12000:method==='thread'&&!params.cursor?15000:45000))
      this.waiting.set(id,{resolve,reject,timer,read})
      s.sending=s.sending.then(async()=>{
        if(this.active!==s||!this.waiting.has(id))return
        const msg=await s.encrypt(bytes)
        if(this.active===s)socket.send(msg)
      }).catch(()=>socket.close())
    })
  }
}
export const client=new RemoteClient()
