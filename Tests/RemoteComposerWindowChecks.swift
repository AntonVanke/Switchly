import AppKit
import ApplicationServices
import SQLite3

// Run against a disposable Electron window and a private history database.
// The fixture has no connection to the user's ChatGPT window or the service.
@main
struct RemoteComposerWindowChecks {
    typealias C = DesktopQuestionControl
    static let thread = UUID().uuidString.lowercased()
    static let other = UUID().uuidString.lowercased()
    static let draft = "桌面 123 🚀\n\n保留此行  "

    @MainActor static func main() async throws {
        let modesOnly = CommandLine.arguments.last == "--modes-only"
        guard CommandLine.arguments.count == (modesOnly ? 3 : 2) else {
            throw RemoteCodexError.detail("Expected Electron executable [--modes-only]")
        }
        let physical = realpath(FileManager.default.temporaryDirectory.path, nil)!
        defer { free(physical) }
        let home = URL(fileURLWithPath:String(cString:physical)).appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:home, withIntermediateDirectories:false)
        defer { try? FileManager.default.removeItem(at:home) }
        var db: OpaquePointer?
        precondition(sqlite3_open(home.appendingPathComponent(DesktopIndex.settings).path,&db) == SQLITE_OK)
        defer { sqlite3_close(db) }
        let sql = """
        CREATE TABLE settings(scope,key,value);
        INSERT INTO settings VALUES('global','electron-renderer-content-owner','"fixture"');
        INSERT INTO settings VALUES('global','local-projects','{"first":{"name":"项目甲","rootPaths":["/a"]},"second":{"name":"测试","rootPaths":["/b"]}}');
        INSERT INTO settings VALUES('electron-owner-atoms:fixture','desktop-last-route-v1','"/local/\(thread)"');
        """
        precondition(sqlite3_exec(db,sql,nil,nil,nil) == SQLITE_OK)

        let html = """
        <!doctype html><meta charset="utf-8"><title>ready</title>
        <style>[contenteditable]{white-space:pre-wrap;padding:8px}</style>
        <nav>
          <div class="group/cwd" role="group" aria-label="项目甲">
            <button class="cursor-interaction" aria-expanded="false" onclick="this.setAttribute('aria-expanded','true');this.nextElementSibling.hidden=false">项目甲</button>
            <ul hidden><li>
            <button class="before:pointer-events-auto" onclick="document.title='first';location.hash='/local/\(thread)'">同名插画</button>
          </li></ul></div>
          <div class="group/cwd" role="group" aria-label="测试"><ul><li>
            <button class="before:pointer-events-auto" onclick="document.title='second';location.hash='/local/\(other)'">同名插画</button>
          </li></ul></div>
          <button class="before:pointer-events-auto" onclick="document.title='wrong'">同名插画</button>
          <button class="before:pointer-events-auto" onclick="document.title='wrong'">同名插画</button>
          <button class="before:pointer-events-auto" onclick="navigateQA()">同一对话</button>
          <button class="before:pointer-events-auto" onclick="navigateQA()">同一对话</button>
          <button class="cursor-interaction" onclick="document.title='new';location.hash='/'">新聊天</button>
        </nav><main>
        <div role="group"><div class="ProseMirror" role="textbox" contenteditable>保留回答</div>
             <button class="h-token-button-composer" onclick="document.title='wrong'">发送</button></div>
        <div role="group" class="ComposerLayoutBody-test">
          <div id="draft" class="ProseMirror" role="textbox" aria-multiline="true" contenteditable>\(draft)</div>
          <button class="h-token-button-composer">添加文件等内容</button>
          <button id="picker" aria-haspopup="menu" aria-expanded="false" class="h-token-button-composer"
            onclick="showMenu(options.hidden)">GPT-6.3 Astra   持续</button>
          <button id="project" class="h-token-button-composer" hidden>GPT20X</button>
          <button id="attachment" hidden>移除图片</button>
          <button class="size-token-button-composer" id="submit">发送</button>
        </div></main>
        <aside><button onclick="mode('跟随')">queue</button><button onclick="mode('引导')">steer</button>
          <button onclick="mode('发送')">send</button><button onclick="attachment.hidden=false">attach</button>
          <button onclick="attachment.hidden=true">detach</button>
          <button onclick="location.hash='/';project.hidden=false">new-project</button>
        </aside>
        <div id="options" role="menu" hidden>
          <div id="levels">
            <button role="menuitem" onclick="levels.hidden=true;models.hidden=false">选择模型</button>
            <button role="menuitem" class="SliderKeyboardControl-test" id="slider">推理强度</button>
            <button role="menuitem" onclick="updateDepth(6);showMenu(false)">持续</button>
            <button role="menuitem" id="speed" onclick="toggleSpeed()">启用快速模式</button>
          </div>
          <div id="models" hidden>
            <button role="menuitem" onclick="switchTo('GPT-6.2 Sol')">GPT-6.2 Sol</button>
            <button role="menuitem" onclick="switchTo('GPT-6.3 Astra')">GPT-6.3 Astra</button>
          </div>
        </div>
        <script>
        const input=document.querySelector('#draft'),submit=document.querySelector('#submit')
        const depths=['低','中','高','超高','最大','Ultra','持续']
        let model='GPT-6.3 Astra',depth=6,fast=false
        function showMenu(show) {
          picker.setAttribute('aria-expanded',String(show))
          options.hidden=!show; levels.hidden=false; models.hidden=true
        }
        function switchTo(name) { model=name; updateDepth(1); showMenu(false) }
        function updateDepth(position) {
          depth=position
          picker.textContent=model+' · '+depths[depth]+(fast?' 快速':'')
        }
        function toggleSpeed() {
          fast=!fast; speed.textContent=fast?'启用标准模式':'启用快速模式'
          updateDepth(depth); showMenu(false)
        }
        slider.onkeydown=e=>{
          if(e.key==='ArrowLeft'||e.key==='ArrowRight') updateDepth(depth+(e.key==='ArrowRight'?1:-1))
        }
        let count=0
        function mode(title){submit.textContent=title}
        function navigateQA(){document.title='switched';location.hash='/local/\(other)'}
        function value(){return input.innerText.replace(/\\n+$/,'')}
        function enabled(){submit.disabled=!value() && attachment.hidden}
        input.onpaste=e=>{
          if(!e.clipboardData.files.length)return
          e.preventDefault()
          attachment.hidden=false
          enabled()
        }
        new MutationObserver(()=>setTimeout(enabled,45))
          .observe(input,{subtree:true,childList:true,characterData:true})
        function receive(kind){
          let v=value()
          document.title=[++count,kind,v.replaceAll('\\n','|')+(attachment.hidden?'':'+图')].join('/')
          setTimeout(()=>{
            attachment.hidden=true
            input.textContent=v==='并发'?'新的桌面内容':''
            enabled()
          },120)
        }
        // A successful accessibility press may leave the focused editor untouched.
        submit.onclick=()=>{if(submit.textContent!=='引导')receive(submit.textContent)}
        input.onkeydown=e=>{
          if(!e.metaKey && e.key==='Enter'){
            e.preventDefault()
            receive(submit.textContent)
          }else if(e.metaKey && e.key==='Enter'){
            e.preventDefault()
            receive(submit.textContent==='引导'?'跟随':'引导')
          }
        }
        </script>
        """
        let entry = home.appendingPathComponent("main.cjs")
        try html.write(to:home.appendingPathComponent("editor.html"),atomically:true,encoding:.utf8)
        try """
        const {app,BrowserWindow}=require('electron')
        app.setPath('userData',__dirname)
        app.whenReady().then(()=>{
          app.setAccessibilitySupportEnabled(true)
          const w=new BrowserWindow({width:600,height:370})
          w.loadFile(__dirname+'/editor.html',{hash:'/local/\(thread)'})
          setTimeout(()=>app.quit(),60000)
        })
        """.write(to:entry,atomically:true,encoding:.utf8)
        let process = Process()
        process.executableURL = URL(fileURLWithPath:CommandLine.arguments[1])
        process.arguments = [entry.path, "--disable-background-networking"]
        try process.run()
        defer { if process.isRunning { process.terminate(); process.waitUntilExit() } }
        for _ in 0..<64 {
            try await Task.sleep(for:.milliseconds(90))
            guard let app = NSRunningApplication(processIdentifier:process.processIdentifier),
                  let web = C.windowArea(app),
                  let editor = C.Composer(app:app,home:home,web:web,thread:thread,project:nil),
                  editor.matches() else { continue }
            let root = AXUIElementCreateApplication(process.processIdentifier)
            func title() -> String {
                let window: AXUIElement = C.attribute(root, kAXMainWindowAttribute)!
                return C.attribute(window,kAXTitleAttribute) ?? ""
            }
            func value() -> String { C.attribute(editor.field,kAXValueAttribute) ?? "-" }
            func mode(_ name:String) async throws {
                let node = C.search(web,key:"AXButtonSearchKey",text:name).first { C.label($0) == name }!
                try C.press(node, issue:name)
                try await Task.sleep(for:.milliseconds(140))
            }
            let astra = "gpt-6.3-astra", sol = "gpt-6.2-sol"
            let catalog: [RemoteModelOptions.Object] = [
                ["id":astra,"name":"GPT-6.3-Astra","depths":["max","ultra","persistent"],"fast":true],
                ["id":sol,"name":"GPT-6.2-Sol","depths":["medium","high"],"fast":true]
            ]
            func change(_ target: C.Composer, _ model: String, _ depth: String, fast: Bool? = nil) async throws {
                var params: RemoteModelOptions.Object = ["model":model, "depth":depth]
                params["fast"] = fast
                let requested = try RemoteModelOptions.Choice(params,models:catalog)!
                let result = try await target.switchModel(requested,models:catalog) {}
                precondition(result["model"] as? String == model && result["depth"] as? String == depth)
                if let fast { precondition(result["fast"] as? Bool == fast) }
                precondition(value() == draft && title() == "ready")
                precondition(C.search(web,key:"AXButtonSearchKey",text:"移除图片").count == 1)
            }
            precondition(RemoteModelOptions.selection("GPT-6.3 Astra disabled",models:catalog) == nil)
            precondition(RemoteModelOptions.selection("GPT-6.3 Astra Extra high",models:catalog)?["depth"] as? String == "xhigh")
            precondition(RemoteModelOptions.selection("GPT-6.3 Astra 持续",models:catalog+catalog) == nil)
            precondition(C.currentModel(app,home:home,models:catalog,thread:other) == nil)
            precondition(C.currentModel(app,home:home,models:catalog,thread:thread)?["depth"] as? String == "persistent")
            precondition(C.matchingComposer(app,home:home,thread:nil,project:nil) == nil)
            try await mode("attach")
            let open = C.search(web,key:"AXButtonSearchKey",text:"GPT-6.3").first!
            let request = try RemoteModelOptions.Choice(["model":sol,"depth":"high"],models:catalog)!
            try C.press(open, issue:"fixture picker")
            try await Task.sleep(for:.milliseconds(150))
            do {
                _ = try await editor.switchModel(request,models:catalog) {}
                preconditionFailure("preexisting Mac menu was changed")
            } catch RemoteCodexError.detail(let message) { precondition(message.contains("菜单")) }
            precondition(C.attribute(open,kAXExpandedAttribute) == true)
            try C.press(open, issue:"fixture picker")
            try await Task.sleep(for:.milliseconds(150))
            do {
                _ = try await editor.switchModel(request,models:catalog) {
                    if C.attribute(open,kAXExpandedAttribute) == true { throw RemoteCodexError.disconnected }
                }
                preconditionFailure("revoked picker operation")
            } catch RemoteCodexError.disconnected {}
            try await Task.sleep(for:.milliseconds(150))
            precondition(C.attribute(open,kAXExpandedAttribute) == false)
            precondition(C.currentModel(app,home:home,models:catalog)?["depth"] as? String == "persistent")
            try await change(editor,astra,"ultra")
            try await change(editor,astra,"max")
            try await change(editor,sol,"high",fast:true)
            precondition(C.currentModel(app,home:home,models:catalog)?["model"] as? String == sol)
            try await change(editor,astra,"persistent",fast:false)
            print("Model menu, slider, Persistent, speed, thread isolation and unchanged draft with attachment passed")
            if modesOnly {
                let update = "UPDATE settings SET value='\"/\"' WHERE key='desktop-last-route-v1'"
                precondition(sqlite3_exec(db,update,nil,nil,nil) == SQLITE_OK)
                precondition(C.matchingComposer(app,home:home,thread:nil,project:nil) == nil)
                try await mode("new-project")
                precondition(C.currentModel(app,home:home,models:catalog,thread:thread) == nil)
                precondition(C.currentModel(app,home:home,models:catalog)?["depth"] as? String == "persistent")
                precondition(C.matchingComposer(app,home:home,thread:nil,project:"wrong") == nil)
                let new = try await C.select(app,home:home,thread:nil,project:"GPT20X") {}
                try await change(new,sol,"medium")
                print("Matching new project reused without navigation or submission")
                return
            }
            try await mode("detach")
            var recovered = [String]()
            let choice = try RemoteModelOptions.Choice(["model":"astra","depth":"persistent"],models:[
                ["id":"astra","name":"GPT-6.3-Astra","depths":["persistent"]]
            ])
            func send(_ action:C.Action, _ message:String, _ choice: RemoteModelOptions.Choice? = nil,
                      validate: () async throws -> Void = {}) async throws {
                try await editor.submit(action,text:message,files:[],choice:choice,
                                        recover:{ recovered.append($0) },validate:validate)
            }
            precondition(value() == draft, value().debugDescription)
            try await send(.send,"手机消息 🌿\n\n第二行",choice)
            precondition(title() == "1/发送/手机消息 🌿||第二行",title())
            precondition(value() == draft && recovered.isEmpty, value().debugDescription)
            print("Persistent, multiline text, emoji, separate question field and draft restoration passed")
            try await mode("queue")
            let beforeQueue = title()
            do { try await send(.queue,"1");preconditionFailure("A follow-up touched the live editor") }
            catch RemoteCodexError.detail {}
            precondition(title() == beforeQueue && value() == draft)
            try await send(.steer,"手动引导")
            precondition(title() == "2/引导/手动引导" && value() == draft,title())
            try await mode("steer")
            try await send(.steer,"引导当前轮")
            precondition(title() == "3/引导/引导当前轮" && value() == draft,title())
            do { try await send(.queue,"备用快捷键");preconditionFailure("Queue shortcut submitted") }
            catch RemoteCodexError.detail {}
            precondition(title() == "3/引导/引导当前轮" && value() == draft,title())
            let last = title()
            do {
                try await send(.steer,"撤销") { if value() == "撤销" { throw RemoteCodexError.disconnected } }
                preconditionFailure("stale submission")
            } catch RemoteCodexError.disconnected {}
            precondition(title() == last && value() == draft && recovered.isEmpty)
            try await mode("attach")
            do {
                try await send(.steer,"不可混发")
                preconditionFailure("unexpected attachment")
            } catch RemoteCodexError.detail(let reason) { precondition(reason.contains("附件")) }
            precondition(title() == last && value() == draft)
            try await mode("detach")
            let image = home.appendingPathComponent("图片.png")
            try FileManager.default.copyItem(at:URL(fileURLWithPath:"Remote/web/public/icon-192.png"),to:image)
            for (position, message) in ["手机图片", ""].enumerated() {
                try await editor.submit(.steer,text:message,files:[image],choice:nil,
                                        recover:{ recovered.append($0) }) {}
                precondition(title() == "\(4+position)/引导/\(message)+图",title())
                precondition(value() == draft && recovered.isEmpty)
            }
            try await send(.steer,"并发")
            precondition(value() == "新的桌面内容" && recovered == [draft])
            print("Queue, steer, alternate shortcut, rollback, attachment isolation and concurrent edits passed")
            try await mode("attach")
            var index: OpaquePointer?
            precondition(sqlite3_open(home.appendingPathComponent("state_5.sqlite").path,&index) == SQLITE_OK)
            defer { sqlite3_close(index) }
            let rows = """
            CREATE TABLE threads(id,originator,thread_source,archived,name,title,cwd,project_id);
            INSERT INTO threads VALUES('\(other)','Codex Desktop','user',0,'同一对话','','/b','second');
            INSERT INTO threads VALUES('\(thread)','Codex Desktop','user',0,'同一对话','','/a','first');
            """
            precondition(sqlite3_exec(index,rows,nil,nil,nil) == SQLITE_OK)
            let target = DesktopIndex.Thread(id:other,name:"同一对话",preview:"",directory:"",project:"",updated:0)
            do {
                _ = try await C.select(app,home:home,thread:target,project:nil) {}
                preconditionFailure("ambiguous title")
            } catch RemoteCodexError.detail(let message) { precondition(message.contains("同名")) }
            precondition(sqlite3_exec(index,"DELETE FROM threads WHERE id='\(thread)'",nil,nil,nil) == SQLITE_OK)
            func navigate(_ row: DesktopIndex.Thread?, to route: String, marker: String) async throws {
                let update = Task { @MainActor in
                    for _ in 0..<40 {
                        try await Task.sleep(for:.milliseconds(50))
                        if title() == marker {
                            let sql = "UPDATE settings SET value='\"\(route)\"' WHERE key='desktop-last-route-v1'"
                            precondition(sqlite3_exec(db,sql,nil,nil,nil) == SQLITE_OK)
                            return
                        }
                    }
                    throw RemoteCodexError.timeout
                }
                let next = try await C.select(app,home:home,thread:row,project:nil) {}
                try await update.value
                precondition(next.matches() && value() == "新的桌面内容")
            }
            let setup = """
            UPDATE threads SET name='同名插画';
            INSERT INTO threads VALUES('\(thread)','Codex Desktop','user',0,'同名插画','','/a','first');
            """
            precondition(sqlite3_exec(index,setup,nil,nil,nil) == SQLITE_OK)
            let second = DesktopIndex.Thread(id:other,name:"同名插画",preview:"",directory:"/b",project:"second",updated:0)
            let first = DesktopIndex.Thread(id:thread,name:"同名插画",preview:"",directory:"/a",project:"first",updated:0)
            try await navigate(second,to:"/local/\(other)",marker:"second")
            try await navigate(first,to:"/local/\(thread)",marker:"first")
            precondition(sqlite3_exec(index,"UPDATE threads SET project_id='second' WHERE id='\(thread)'",nil,nil,nil) == SQLITE_OK)
            guard case .ambiguous = C.sidebarDestination(web,home:home,thread:second) else {
                preconditionFailure("another same-project match is hidden")
            }
            print("Both projects with the same chat title and mirrored recent rows selected by ID")
            precondition(sqlite3_exec(index,"DELETE FROM threads WHERE id='\(thread)'; UPDATE threads SET name='同一对话'",nil,nil,nil) == SQLITE_OK)
            try await navigate(target,to:"/local/\(other)",marker:"switched")
            try await navigate(nil,to:"/",marker:"new")
            print("Duplicate sidebar entries, ambiguous titles and leaving a draft with an attachment passed")
            return
        }
        throw RemoteCodexError.timeout
    }
}
