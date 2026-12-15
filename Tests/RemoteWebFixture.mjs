import assert from 'node:assert/strict'
import {spawn} from 'node:child_process'
import {once} from 'node:events'
import {mkdtemp,rm,writeFile} from 'node:fs/promises'
import {createRequire} from 'node:module'
import {tmpdir} from 'node:os'
import {join} from 'node:path'
import {fileURLToPath} from 'node:url'

export async function runWebFixture(electron,name,source){
  assert.ok(electron,'Provide an Electron executable')
  const web=fileURLToPath(new URL('../Remote/web/',import.meta.url))
  const {build}=await import(createRequire(join(web,'package.json')).resolve('vite'))
  const temp=await mkdtemp(join(tmpdir(),'switchly-'+name+'-'))
  try{
    const entry=join(web,'src',name+'-checks.ts')
    await build({root:web,configFile:false,publicDir:false,logLevel:'error',
      define:{'process.env.NODE_ENV':'"production"'},
      plugins:[{name:'test-entry',resolveId(id){if(id===entry)return entry},load(id){if(id===entry)return source}}],
      build:{outDir:temp,emptyOutDir:false,lib:{entry,name:'Checks',formats:['iife'],fileName:()=>'test.js'}}})
    await writeFile(join(temp,'index.html'),'<meta charset="utf-8"><body><script src="test.js"></script>')
    const main=join(temp,'test.cjs')
    await writeFile(main,[
      "const {app,BrowserWindow}=require('electron')",
      "app.setPath('userData',__dirname+'/profile')",
      "app.dock?.hide()",
      "app.whenReady().then(async()=>{",
      " const w=new BrowserWindow({show:false,webPreferences:{backgroundThrottling:false}})",
      " await w.loadFile(__dirname+'/index.html')",
      " await w.webContents.executeJavaScript('window.check||Promise.reject(Error(\\'missing test\\'))')",
      " app.exit(0)",
      "}).catch(e=>{console.error(e);app.exit(1)})",
      "setTimeout(()=>app.exit(2),18000)"
    ].join('\n'))
    const [status]=await once(spawn(electron,[main,'--disable-background-networking'],{stdio:'inherit'}),'exit')
    assert.equal(status,0)
  }finally{await rm(temp,{recursive:true,force:true})}
}
