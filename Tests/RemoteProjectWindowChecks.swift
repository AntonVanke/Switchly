import AppKit
import ApplicationServices
import SQLite3

// No desktop service, account, folder creation or composer submissions.
@main
struct RemoteProjectWindowChecks {
    typealias C = DesktopQuestionControl
    @MainActor static func main() async throws {
        let physical = realpath(FileManager.default.temporaryDirectory.path, nil)!
        defer { free(physical) }
        let local = URL(fileURLWithPath:String(cString:physical)).appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:local, withIntermediateDirectories:false)
        defer { try? FileManager.default.removeItem(at:local) }
        let html = """
        <!doctype html><meta charset="utf-8"><title>Ready</title>
        <button id="show" onclick="nav.hidden=false;this.hidden=true">展开边栏</button>
        <nav id="nav" hidden>
        <button id="add" onclick="start()">添加新项目</button>
        <button aria-label="在 研究 🐳 中开始新聊天" onkeydown="if(event.key===' ')keyed=true" onclick="openProject()">+</button>
        <button class="focus-visible:outline-solid" onclick="badge.hidden=true;document.title='New'">新聊天</button>
        </nav>
        <main>
          <div id="layout" role="group">
          <div class="ComposerLayoutBody-test" role="group">
            <button id="badge" class="h-token-button-composer" hidden>研究 🐳</button>
            <div id="draft" class="ProseMirror" role="textbox" contenteditable aria-multiline="true">原有草稿</div>
            <button id="send" class="size-token-button-composer" onclick="document.title='wrong'">发送</button>
          </div>
          <button id="selector" class="h-token-button-composer" aria-haspopup="menu" hidden>切换项目：研究 🐳</button>
          </div>
        </main>
        <aside>
          <button onclick="reset('direct')">direct</button>
          <button onclick="reset('cloud')">cloud</button>
          <button onclick="reset('draft')">draft</button>
          <button onclick="reset('menu')">menu</button>
          <button onclick="reset('modern')">modern</button>
          <button onclick="selector.textContent='切换项目：另一个项目'">other-project</button>
        </aside>
        <div id="popup"></div>
        <script>
          let flow='menu',steps=0,keyed=false
          let submissions=0
          new MutationObserver(()=>{send.disabled=!draft.innerText.trim()})
            .observe(draft,{subtree:true,childList:true,characterData:true})
          draft.onkeydown=e=>{
            if(e.key!=='Enter')return
            e.preventDefault()
            document.title=[++submissions,selector.innerText,draft.innerText.trim()].join('/')
            draft.textContent=''
          }
          function reset(value){popup.innerHTML='';flow=value;document.title=value}
          function openProject(){
            if(flow!=='modern'){badge.hidden=false;document.title='Project';keyed=false;return}
            if(!keyed){document.title='ignored';return}
            layout.className='group/home-composer-layout'
            selector.hidden=false;document.title='Focused'
          }
          function start(){
            if(flow!=='menu'){showForm();return}
            popup.innerHTML='<div role=menu><button role=menuitem onclick="picker()">从头开始</button><button role=menuitem onclick="wrong()">使用现有文件夹</button></div>'
          }
          function wrong(){document.title='wrong'}
          function picker(){
            popup.innerHTML='<div role="dialog" aria-label="创建项目"><span>项目类型</span><label><input name="type" type="radio" checked>云端</label><label><input name="type" id="local" type="radio">本地 在计算机上编辑、运行和测试文件</label><button onclick="window.local.checked?showForm():wrong()">下一步</button></div>'
          }
          function showForm(){
            popup.innerHTML='<div role="dialog" aria-label="创建项目"><input id="nameInput" aria-label="项目名称" placeholder="项目名称" value="'+(flow==='draft'?'不可覆盖':'')+'"><span>'+(flow==='cloud'?'云端':'源文件夹')+'</span><button id="confirm" disabled>创建项目</button></div>'
            const name=document.querySelector('#nameInput')
            name.oninput=()=>{document.title='typing';confirmButton.disabled=!name.value}
            const confirmButton=document.querySelector('#confirm')
            confirmButton.onclick=()=>{document.title=flow+':'+(++steps)+':'+name.value;popup.innerHTML=''}
          }
        </script>
        """
        try html.write(to:local.appendingPathComponent("project.html"),atomically:true,encoding:.utf8)
        let entry = local.appendingPathComponent("main.cjs")
        try """
        const {app,BrowserWindow}=require('electron')
        app.setPath('userData',__dirname)
        app.whenReady().then(()=>{
          app.setAccessibilitySupportEnabled(true)
          const w=new BrowserWindow({width:760,height:590})
          w.loadFile(__dirname+'/project.html',{hash:'/'})
          setTimeout(()=>app.quit(),60000)
        })
        """.write(to:entry,atomically:true,encoding:.utf8)
        var db: OpaquePointer?
        precondition(sqlite3_open(local.appendingPathComponent(DesktopIndex.settings).path,&db)==SQLITE_OK)
        defer { sqlite3_close(db) }
        let sql = """
        CREATE TABLE settings(scope,key,value);
        INSERT INTO settings VALUES('global','electron-renderer-content-owner','"fixture"');
        INSERT INTO settings VALUES('electron-owner-atoms:fixture','desktop-last-route-v1','"/"');
        INSERT INTO settings VALUES('global','local-projects','{"id":{"name":"研究 🐳","rootPaths":[]}}');
        """
        precondition(sqlite3_exec(db,sql,nil,nil,nil)==SQLITE_OK)
        let process = Process()
        process.executableURL = URL(fileURLWithPath:CommandLine.arguments[1])
        process.arguments = [entry.path,"--disable-background-networking"]
        try process.run()
        defer { if process.isRunning { process.terminate(); process.waitUntilExit() } }
        for _ in 0..<80 {
            try await Task.sleep(for:.milliseconds(100))
            guard let app = NSRunningApplication(processIdentifier:process.processIdentifier),
                  let web = C.windowArea(app), !C.search(web,key:"AXButtonSearchKey",text:"展开边栏").isEmpty else { continue }
            func title() -> String {
                let win: AXUIElement = C.attribute(AXUIElementCreateApplication(process.processIdentifier),kAXMainWindowAttribute)!
                return C.attribute(win,kAXTitleAttribute) ?? ""
            }
            func choose(_ mode:String) async throws {
                let node = C.search(web,key:"AXButtonSearchKey",text:mode).first { C.label($0) == mode }!
                try C.press(node,issue:mode)
                try await Task.sleep(for:.milliseconds(150))
            }
            for (i,mode) in ["menu","direct","cloud","draft"].enumerated() {
                try await choose(mode)
                do {
                    try await C.createProject(app,name:"研究 🐳") {}
                    try await Task.sleep(for:.milliseconds(150))
                    precondition(i < 2 && title() == "\(mode):\(i+1):研究 🐳", "Unexpected dialog \(title())")
                } catch {
                    guard i > 1 else { throw error }
                    precondition(title() == mode, "Changed foreign form \(title())")
                }
            }
            try await choose("direct")
            var checks = 0
            do {
                try await C.createProject(app,name:"取消") {
                    checks += 1
                    if checks >= 2 { throw CancellationError() }
                }
                preconditionFailure("Changed session must abort")
            } catch is CancellationError {}
            precondition(title() == "direct")
            try await choose("menu")
            for project in ["研究 🐳",nil] {
                let editor = try await C.select(app, home:local, thread:nil, project:project) {}
                precondition(title() == (project == nil ? "New":"Project"))
                precondition((C.attribute(editor.field,kAXValueAttribute) as String?)?.hasPrefix("原有草稿") == true)
            }
            try await choose("modern")
            func settings(_ sql:String) {
                precondition(sqlite3_exec(db,sql,nil,nil,nil)==SQLITE_OK)
            }
            let remove = "DELETE FROM settings WHERE key='desktop-last-route-v1';"
            settings(remove)
            func matches(_ name:String?) -> Bool { C.matchingComposer(app,home:local,thread:nil,project:name) != nil }
            precondition(!matches(nil) && !matches("研究 🐳"))
            let editor = try await C.select(app,home:local,thread:nil,project:"研究 🐳") {}
            precondition(title()=="Focused" && editor.matches() && !matches(nil) && !matches("错误项目"))
            precondition((C.attribute(editor.field,kAXValueAttribute) as String?)?.hasPrefix("原有草稿") == true)
            try await editor.submit(.send,text:"你好",files:[],choice:nil,
                                    recover:{ _ in preconditionFailure("Lost project draft") }) {}
            precondition(title()=="1/切换项目：研究 🐳/你好")
            precondition((C.attribute(editor.field,kAXValueAttribute) as String?)?.hasPrefix("原有草稿") == true)
            settings("INSERT INTO settings VALUES('electron-owner-atoms:fixture','desktop-last-route-v1','broken');")
            precondition(!editor.matches())
            settings("UPDATE settings SET value='\"/local/123\"' WHERE key='desktop-last-route-v1';")
            precondition(!editor.matches())
            settings(remove)
            try await choose("other-project")
            precondition(!editor.matches() && !matches(nil))
            settings("DELETE FROM settings WHERE key='electron-renderer-content-owner';")
            precondition(!matches("另一个项目"))
            print("PASS desktop project creation, focused navigation, route-less home, first submission, conflicting routes, project identity, cancellation, existing draft and unassigned chat")
            return
        }
        throw RemoteCodexError.detail("Project fixture unavailable")
    }
}
