import AppKit
import ApplicationServices

// Disposable, file-only Chromium page. The driver scopes every lookup to the child PID.
@main
struct RemoteQuestionWindowChecks {
    typealias Control = DesktopQuestionControl
    typealias Reply = RemoteCodexContent.Reply

    @MainActor static func main() async throws {
        guard CommandLine.arguments.count == 2 else { throw RemoteCodexError.detail("Expected Electron executable") }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let entry = directory.appendingPathComponent("main.cjs")
        try """
        const {app,BrowserWindow}=require('electron')
        app.setPath('userData',__dirname)
        app.whenReady().then(()=>{
          app.setAccessibilitySupportEnabled(true)
          const window=new BrowserWindow({width:760,height:680})
          window.loadFile(__dirname+'/card.html')
          setTimeout(()=>app.quit(),60000)
        })
        """.write(to:entry, atomically:true, encoding:.utf8)
        let first = "如果明天放假，你最想做什么？可以点选一项，也可以自己输入答案。"
        let choices = ["🌊 去海边散步","⛰️ 去爬山","🎬 在家看电影","😴 睡到自然醒"]
        try """
        <!doctype html><meta charset=utf-8>
        <meta http-equiv="Content-Security-Policy" content="default-src 'none';script-src 'unsafe-inline'">
        <title>ready</title>
        <main>
          <article>如果明天放假，你最想做什么？可以点选一项，也可以自己输入答案。</article>
          <section class="@container/request-card" role="group" aria-label="提问卡片">
            <div>如果明天放假，你最想做什么？</div><div>可以点选一项，也可以自己输入答案。</div>
            <div role="radiogroup">
              <button role="radio" aria-checked="false">🌊 去海边散步（推荐）</button>
              <button role="radio" aria-checked="false">⛰ 去爬山</button>
              <button role="radio" aria-checked="false">🎬 在家看电影</button>
              <button role="radio" aria-checked="false">😴 睡到自然醒</button>
            </div>
            <textarea placeholder="或自行撰写回复"></textarea>
          </section>
          <footer><textarea oninput="document.title='wrong'">保留原草稿</textarea>
            <button class="size-token-button-composer" onclick="document.title='wrong'">发送</button>
          </footer>
        </main>
        <script>
        const panel=document.querySelector('section')
        const article=document.querySelector('article')
        // Radio search on some Chromium builds returns 256 unrelated nodes.
        for(let i=0;i<300;i++)article.appendChild(document.createElement('span')).textContent='·'
        let presses=0
        function input(title,when,action,after){
          document.title=title
          panel.innerHTML='<div>'+title+'</div><textarea placeholder="输入你的回答"></textarea>'
          const field=panel.querySelector('textarea')
          field.addEventListener(when,()=>{
            const button=document.createElement('button')
            button.innerText=action
            button.onclick=()=>{
              if(field.value!=='折叠屏 123 🍵\\n第二行'||document.querySelector('footer textarea').value!=='保留原草稿'){
                document.title='wrong';return
              }
              presses++;after()
            }
            panel.appendChild(button)
          },{once:true})
        }
        for(const [i,b] of [...document.querySelectorAll('[role=radio]')].entries())b.onclick=()=>{
          if(i!==3||presses++){document.title='wrong';return}
          b.setAttribute('aria-checked','true')
          setTimeout(()=>input('补充说明','focus','下一题',()=>input('填写备注','input','发送',manualCard)),180)
        }
        function manualCard(){
          document.title='received '+presses
          panel.innerHTML='<div>选择时间</div><div role="radiogroup"><button role="radio" aria-checked="false">上午</button><button role="radio" aria-checked="false">下午</button></div><button disabled>提交回答</button>'
          const [am,pm,submit]=panel.querySelectorAll('button')
          am.onclick=()=>document.title='wrong'
          pm.onclick=()=>{
            if(presses++!==3){document.title='wrong';return}
            pm.setAttribute('aria-checked','true')
            document.title='selected'
            setTimeout(()=>{submit.disabled=false;document.title='confirmation ready'},140)
          }
          submit.onclick=()=>{
            document.title=presses++===4&&pm.getAttribute('aria-checked')==='true'?'received 5':'wrong'
            if(document.title==='received 5')showModernCard()
          }
        }
        function showModernCard(){
          panel.innerHTML='<h2>如果明天放假，你最想做什么？</h2><div role="radiogroup"></div>'+
            '<div class="ProseMirror" role="textbox" aria-label="或自行撰写回复" contenteditable="true"><p><br></p></div>'+
            '<div><button>跳过</button><button class="h-token-button-composer">发送</button></div>'
          const choices=['🌊 去海边散步','⛰️ 去爬山','🎬 在家看电影','😴 睡到自然醒']
          const [skip,send]=panel.querySelectorAll('button')
          skip.onclick=()=>document.title='wrong'
          let selected=-1
          choices.forEach((label,index)=>{
            const b=document.createElement('button')
            b.setAttribute('role','radio')
            b.setAttribute('aria-label',label)
            b.setAttribute('aria-checked','false')
            b.innerHTML='<span aria-hidden="true">'+(index+1)+'</span><span>'+label+'</span>'
            let key=false
            b.onkeydown=e=>{key=e.code==='Space'}
            b.onclick=()=>{
              // Exercise a page where a synthetic press reports success but does nothing.
              if(!key)return
              if(index!==3||selected!==-1||presses++!==5){document.title='wrong';return}
              selected=index
              b.setAttribute('aria-checked','true')
            }
            panel.querySelector('[role=radiogroup]').appendChild(b)
          })
          send.onclick=()=>{
            if(presses++!==6||selected!==3||document.querySelector('footer textarea').value!=='保留原草稿'){
              document.title='wrong';return
            }
            document.title='received 7'
            send.disabled=true
            panel.querySelector('h2').innerText='未响应的提问'
            for(const b of panel.querySelectorAll('[role=radio]')){
              b.setAttribute('aria-checked','false')
              b.onclick=()=>document.title='unchanged'
            }
          }
        }
        const initial=[...panel.childNodes]
        const footerField=document.querySelector('footer textarea')
        const header='<button disabled>上一题</button><span>第 1 题，共 2 题</span><button>下一题</button>'
        const editor='<div class="ProseMirror" style="white-space:pre-wrap" role="textbox" contenteditable="true"><p><br></p></div>'
        const skip='<button class="h-token-button-composer">跳过</button>'
        panel.innerHTML=header+'<h2>提交结果如何？</h2><div role="radiogroup">'+
          '<button role="radio" aria-checked="true">等待</button><button role="radio" aria-checked="false">完成</button></div>'+
          editor+skip+'<button class="h-token-button-composer" disabled>下一步</button>'
        const [prev,browse,pending,done,omit,next]=panel.querySelectorAll('button')
        const wrong=()=>document.title='wrong'
        browse.onclick=omit.onclick=pending.onclick=wrong
        done.onclick=()=>{
          pending.setAttribute('aria-checked','false')
          done.setAttribute('aria-checked','true')
          next.disabled=false
        }
        next.onclick=()=>{
          if(document.title!=='ready'||done.getAttribute('aria-checked')!=='true')return wrong()
          panel.innerHTML='<button>上一题</button><span>第 2 题，共 2 题</span><button disabled>下一题</button>'+
            '<h2>输入两行文字</h2>'+editor+skip+'<button class="h-token-button-composer">发送</button>'
          const [back,forward,skipText,send]=panel.querySelectorAll('button')
          back.onclick=skipText.onclick=wrong
          send.onclick=()=>{
            const value=panel.querySelector('.ProseMirror').innerText.trimEnd()
            if(document.title!=='ready'||value!=='折叠屏 123 🍵\\n第二行'||footerField.value!=='保留原草稿')return wrong()
            panel.replaceChildren(...initial)
            document.title='two answers'
          }
        }
        </script>
        """.write(to:directory.appendingPathComponent("card.html"), atomically:true, encoding:.utf8)
        let process = Process()
        process.executableURL = URL(fileURLWithPath:CommandLine.arguments[1])
        process.arguments = [entry.path,"--disable-background-networking"]
        try process.run()
        defer { if process.isRunning { process.terminate(); process.waitUntilExit() } }
        let owner = AXUIElementCreateApplication(process.processIdentifier)
        for _ in 0..<90 {
            try await Task.sleep(for:.milliseconds(100))
            guard let window: AXUIElement = Control.attribute(owner,kAXMainWindowAttribute),
                  let web = Control.area(window), Control.attribute(window,kAXTitleAttribute) == "ready" else { continue }
            let pick = Reply(question:first, text:choices[3], isOption:true, options:choices)
            func selected() -> Bool { process.isRunning && Control.area(window) == web }
            func expect(_ title: String) async throws {
                for _ in 0..<24 {
                    if Control.attribute(window,kAXTitleAttribute) == title { return }
                    try await Task.sleep(for:.milliseconds(50))
                }
                let actual: String = Control.attribute(window,kAXTitleAttribute) ?? "window gone"
                throw RemoteCodexError.detail("Expected \(title), got \(actual)")
            }
            let text = "折叠屏 123 🍵\n第二行"
            let status = Reply(question:"提交结果如何？",text:"完成",isOption:true,options:["等待","完成"])
            let note = Reply(question:"输入两行文字",text:text,isOption:false)
            try await Control.fill([status,note],in:web,validate:{},selected:selected)
            try await expect("two answers")
            print("Question navigation ignored, footer advanced and multiline answer submitted once")
            for mismatch in [Reply(question:"错误题目", text:choices[3], isOption:true, options:choices),
                             Reply(question:first, text:choices[3], isOption:true, options:Array(choices.reversed()))] {
                do {
                    try await Control.fill([mismatch], in:web, validate:{}, selected:selected)
                    preconditionFailure("A different card was accepted")
                } catch { precondition(Control.attribute(window,kAXTitleAttribute) == "two answers") }
            }
            let replies = [pick, Reply(question:"补充说明",text:text,isOption:false), Reply(question:"填写备注",text:text,isOption:false)]
            try await Control.fill(replies,in:web,validate:{},selected:selected)
            try await expect("received 3")
            let confirm = Reply(question:"选择时间",text:"下午",isOption:true,options:["上午","下午"])
            try await Control.fill([confirm],in:web,validate:{},selected:selected)
            try await expect("received 5")
            let modern = Reply(question:"如果明天放假，你最想做什么？",text:choices[3],isOption:true,options:choices)
            try await Control.fill([modern],in:web,validate:{},selected:selected)
            try await expect("received 7")
            let ignored = Reply(question:"未响应的提问",text:choices[3],isOption:true,options:choices)
            do {
                try await Control.fill([ignored],in:web,validate:{},selected:selected)
                preconditionFailure("Unchanged card was treated as confirmed")
            } catch RemoteCodexError.unconfirmed {
                try await expect("unchanged")
            }
            print("Card identity, automatic and manual advance, focused radio, ignored presses, multiline reply and untouched composer passed")
            return
        }
        throw RemoteCodexError.timeout
    }
}
