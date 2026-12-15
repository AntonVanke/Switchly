import AppKit
import ApplicationServices
import SQLite3

// This executable is compiled without RemoteCodexProcess.swift. Bind only to
// the child editor launched by this test, never to a real desktop account.
struct DesktopOwner: Equatable {
    let desktop: pid_t
    @MainActor static var child: Process?
    @MainActor static func current() -> DesktopOwner? {
        guard let child, child.isRunning else { return nil }
        return DesktopOwner(desktop:child.processIdentifier)
    }
    @MainActor func application() throws -> NSRunningApplication {
        guard Self.current() == self, let app = NSRunningApplication(processIdentifier:desktop) else {
            throw RemoteCodexError.disconnected
        }
        return app
    }
}

@main
struct RemoteFollowWindowChecks {
    typealias Object = [String:Any]
    @MainActor static func main() async throws {
        let fm = FileManager.default
        let physical = realpath(fm.temporaryDirectory.path, nil)!
        defer { free(physical) }
        let home = URL(fileURLWithPath:String(cString:physical)).appendingPathComponent(UUID().uuidString)
        let sessions = home.appendingPathComponent("sessions")
        try fm.createDirectory(at:sessions,withIntermediateDirectories:true)
        defer { try? fm.removeItem(at:home) }
        let id = UUID().uuidString.lowercased()
        let log = sessions.appendingPathComponent("rollout-test-\(id)_\(UUID().uuidString.lowercased()).jsonl")
        func database(_ name:String, _ sql:String) {
            var db: OpaquePointer?
            precondition(sqlite3_open(home.appendingPathComponent(name).path,&db) == SQLITE_OK)
            defer { sqlite3_close(db) }
            precondition(sqlite3_exec(db,sql,nil,nil,nil) == SQLITE_OK)
        }
        database("state_5.sqlite","""
            CREATE TABLE threads(id,rollout_path,originator,thread_source,archived,
                name,title,preview,first_user_message,cwd,project_id,updated_at,model,reasoning_effort);
            INSERT INTO threads(id,rollout_path,originator,thread_source,archived,name)
                VALUES('\(id)','\(log.path.replacingOccurrences(of:"'",with:"''"))','Codex Desktop','user',0,'排队验证');
            """)
        database(DesktopIndex.settings,"""
            CREATE TABLE settings(scope,key,value);
            INSERT INTO settings VALUES('global','electron-renderer-content-owner','"fixture"');
            INSERT INTO settings VALUES('electron-owner-atoms:fixture','desktop-last-route-v1','"/local/\(id)"');
            """)
        let html = """
        <!doctype html><meta charset="utf-8"><title>Ready</title>
        <main><h1>排队验证</h1><div role="group" class="ComposerLayoutBody-test">
          <div style="white-space:pre-wrap" class="ProseMirror" id="field" role="textbox" contenteditable aria-multiline="true">桌面草稿</div>
          <button class="h-token-button-composer">GPT-6.3 Astra 持续</button>
          <button class="size-token-button-composer" id="action">引导</button>
        </div></main>
        <script>
        let count=0
        new MutationObserver(()=>{ action.disabled=!field.innerText.trim() })
          .observe(field,{childList:true,subtree:true,characterData:true})
        field.onkeydown=e=>{
          if(e.key!=='Enter')return
          e.preventDefault()
          const text=field.innerText.trim()
          const kind=e.metaKey?(action.innerText==='排队'?'引导':'排队'):action.innerText
          document.title=JSON.stringify([++count,kind,text])
          field.textContent=''
        }
        </script>
        """
        let main = """
        const {app,BrowserWindow}=require('electron'),fs=require('fs')
        app.setPath('userData',__dirname)
        app.whenReady().then(()=>{
          app.setAccessibilitySupportEnabled(true)
          const win=new BrowserWindow({width:660,height:440})
          let turn='active',idle=false
          function event(type,data={}){
            fs.appendFileSync(__dirname+'/sessions/\(log.lastPathComponent)',JSON.stringify({
              timestamp:new Date().toISOString(),type:'event_msg',payload:{type,turn_id:turn,...data}})+'\\n')
          }
          function end(){
            idle=true
            win.webContents.executeJavaScript("action.innerText='发送'").then(()=>event('task_complete'))
          }
          event('task_started')
          win.on('page-title-updated',(_,title)=>{
            if(!title.startsWith('['))return
            const [number,kind,text]=JSON.parse(title)
            fs.appendFileSync(__dirname+'/actions',kind+' '+text+'\\n')
            if(kind==='排队'||idle!==(kind==='发送'))return
            if(idle){turn='next-'+number;idle=false;event('task_started')}
            setTimeout(()=>{
              event('item_completed',{item:{type:'UserMessage',id:'message-'+number,content:[{type:'text',text:text+'\\n'}]}})
              if(kind==='发送')setTimeout(end,700)
            },text==='延迟回执'?4400:60)
          })
          win.loadFile(__dirname+'/test.html',{hash:'/local/\(id)'})
          const poll=setInterval(()=>{
            if(fs.existsSync(__dirname+'/finish')){clearInterval(poll);end()}
          },100)
          setTimeout(()=>app.quit(),60000)
        })
        """
        let entry = home.appendingPathComponent("test.cjs")
        try main.write(to:entry,atomically:true,encoding:.utf8)
        try html.write(to:home.appendingPathComponent("test.html"),atomically:true,encoding:.utf8)
        let process = Process()
        process.executableURL = URL(fileURLWithPath:CommandLine.arguments[1])
        process.arguments = [entry.path,"--disable-background-networking"]
        try process.run()
        DesktopOwner.child = process
        defer {
            if process.isRunning { process.terminate(); process.waitUntilExit() }
            DesktopOwner.child = nil
        }
        typealias C = DesktopQuestionControl
        let device = UUID().uuidString
        let queue = RemoteFollowQueue(root:home.appendingPathComponent("queue"))
        queue.connect(device,key:Data(repeating:3,count:32))
        let bridge = RemoteCodex(home:home,followUps:queue) { _ in }
        bridge.desktopTasksEnabled = true
        defer { bridge.stop() }
        func wait(_ name:String, _ ready:()->Bool) async throws {
            for _ in 0..<140 {
                if ready() { return }
                try await Task.sleep(for:.milliseconds(100))
            }
            throw RemoteCodexError.detail(name + ": " + (queue.items(id).compactMap(\.issue).first ?? "timeout"))
        }
        try await wait("launch") { NSRunningApplication(processIdentifier:process.processIdentifier)?.isFinishedLaunching == true }
        let app = try DesktopOwner.current()!.application()
        func draft() -> String? {
            guard let c = C.matchingComposer(app,home:home,thread:id,project:nil) else { return nil }
            return (C.attribute(c.field,kAXValueAttribute) as String?)?.trimmingCharacters(in:.whitespacesAndNewlines)
        }
        func actions() -> String { (try? String(contentsOf:home.appendingPathComponent("actions"),encoding:.utf8)) ?? "" }
        try await wait("editor") { draft()=="桌面草稿" }
        func call(_ method:String,_ params:Object) async throws -> Object {
            var input = params
            input["threadId"] = id
            input["expectedTurnId"] = "active"
            return try await bridge.handle(["method":method,"params":input],device:device)
        }
        func follow(_ text:String) async throws -> String {
            let reply = try await call("enqueue",["clientMessageId":UUID().uuidString,"mode":"follow","text":text])
            return reply["queued"] as! String
        }
        let one = try await follow("第一条")
        let two = try await follow("立即引导")
        let three = try await follow("延迟回执")
        precondition(actions().isEmpty && draft()=="桌面草稿")
        let reply = try await call("queued",["token":two,"action":"steer"])
        precondition(reply["turnId"] as? String == "active" && queue.items(id).map(\.token)==[one,three])
        let delayed = try await call("queued",["token":three,"action":"steer"])
        precondition(delayed["unconfirmed"] != nil && queue.items(id).last?.state == .uncertain)
        let four = try await follow("第四条 🌊")
        precondition(queue.items(id).map(\.token)==[one,three,four])
        do {
            _ = try await call("queued",["token":three,"action":"steer"])
            preconditionFailure("Repeated an unconfirmed action")
        } catch RemoteCodexError.detail {}
        try await wait("receipt") { queue.items(id).map(\.token)==[one,four] }
        let before = "引导 立即引导\n引导 延迟回执\n"
        precondition(actions()==before && draft()=="桌面草稿",actions())
        try Data().write(to:home.appendingPathComponent("finish"))
        try await wait("ordered queue") { queue.items(id).isEmpty }
        precondition(actions()==before+"发送 第一条\n发送 第四条 🌊\n" && draft()=="桌面草稿",actions())
        print("PASS four follow-ups, targeted steer, late receipt, exact once, ordered turns and preserved draft")
    }
}
