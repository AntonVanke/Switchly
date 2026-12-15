import AppKit
import SQLite3

// This fixture only starts the specified Electron renderer. No ChatGPT process or real account is used.
@MainActor private final class ResumeWindow: DesktopSwitchLifecycle {
    let home: URL
    let binary: URL
    let thread = UUID().uuidString.lowercased()
    var turn = UUID().uuidString.lowercased()
    var file: URL { home.appendingPathComponent("sessions/rollout-qa-\(thread).jsonl") }
    var script: URL { home.appendingPathComponent("main.cjs") }
    var process: Process?
    var mode = "launch"
    var account = "A"

    init(home:URL, binary:URL) throws {
        self.home = home
        self.binary = binary
        try FileManager.default.createDirectory(at:file.deletingLastPathComponent(), withIntermediateDirectories:true)
        try db("state_5.sqlite","""
        CREATE TABLE threads(id, rollout_path, archived, originator, thread_source);
        INSERT INTO threads VALUES('\(thread)','\(file.path.replacingOccurrences(of:"'",with:"''"))',0,'Codex Desktop','user');
        """)
        try db(".codex-global-state.sqlite","CREATE TABLE settings(scope,key,value);")
        try select("A")
        try """
        const {app,BrowserWindow}=require('electron'),fs=require('fs')
        const [mode,execution]=process.argv.slice(2)
        app.setPath('userData',__dirname)
        app.whenReady().then(()=>{
          app.setAccessibilitySupportEnabled(true)
          const w=new BrowserWindow({width:720,height:520})
          const signal=v=>fs.appendFileSync(__dirname+'/events',v+'\\n')
          w.webContents.on('page-title-updated',(_,v)=>{
            if(v==='Ready')return
            signal(mode+':'+v)
            if(v==='resume:1')setTimeout(()=>{
              const payload={type:'task_started',turn_id:execution,root_turn_id:execution,
                turn_attribution:{turn_trigger:'resume_interrupted_task'},started_at:Math.floor(Date.now()/1000)}
              const events=[payload]
              if(mode==='instant')events.push({...payload,type:'task_complete'})
              fs.appendFileSync(\(String(reflecting:file.path)),events.map(payload=>JSON.stringify({type:'event_msg',payload})+'\\n').join(''))
            },mode==='slow'?5500:120)
          })
          w.loadFile(__dirname+'/resume.html',{hash:'/local/\(thread)',query:{mode}}).then(()=>{
            if(mode==='minimized') w.minimize()
            if(mode==='background') app.hide()
          })
          setTimeout(()=>app.quit(),45000)
        })
        """.write(to:script,atomically:true,encoding:.utf8)
        try """
        <!doctype html><meta charset="utf-8"><title>Ready</title>
        <style>main{position:absolute;bottom:32px;left:80px;right:80px}
          button{width:32px;height:32px;border-radius:100%;float:right}main div{padding:10px}</style>
        <aside><button onclick="document.title='wrong'">继续</button></aside>
        <main><div role="group" class="ComposerLayoutBody-qa">
          <div id="draft" role="textbox" contenteditable class="ProseMirror">本地草稿</div>
          <button id="play" class="size-token-button-composer rounded-full" aria-label="继续"><span aria-hidden="true">▶︎</span></button>
        </div></main>
        <script>
          let count=0
          const mode=new URLSearchParams(location.search).get('mode')
          draft.oninput=()=>document.title='changed'
          play.onclick=()=>{
            document.title=(document.activeElement===play?'resume:':'unfocused:')+(++count)
          }
          if(mode==='slow'){
            play.disabled=true
            setTimeout(()=>play.disabled=false,1100)
          }
          if(mode==='changed')play.onfocus=()=>play.setAttribute('aria-label','发送')
          if(mode==='remount')play.onfocus=()=>{
            const old=play,replacement=old.cloneNode(true)
            replacement.onclick=old.onclick
            old.replaceWith(replacement)
          }
          if(mode==='background')play.setAttribute('aria-label','Resume')
        </script>
        """.write(to:home.appendingPathComponent("resume.html"),atomically:true,encoding:.utf8)
    }

    func db(_ name:String, _ sql:String) throws {
        var conn:OpaquePointer?
        defer { sqlite3_close(conn) }
        guard sqlite3_open(home.appendingPathComponent(name).path,&conn) == SQLITE_OK,
              sqlite3_exec(conn,sql,nil,nil,nil) == SQLITE_OK else { throw DesktopSwitchError.taskChanged }
    }

    var login:CodexAccountSnapshot {
        .init(email:"qa@example.invalid",plan:"plus",primary:nil,secondary:nil,fetchedAt:.now,
              signedIn:true,ordinaryUsageAllowed:true,quotaError:nil,accountID:"qa-"+account,userID:account)
    }
    func select(_ id:String) throws {
        account = id
        let key = DesktopTaskContinuation.ownerKey(login)!
        try db(".codex-global-state.sqlite","""
        DELETE FROM settings;
        INSERT INTO settings VALUES('global','electron-renderer-content-owner','"\(key)"');
        INSERT INTO settings VALUES('electron-owner-atoms:\(key)','desktop-last-route-v1','"/local/\(thread)"');
        """)
    }

    func lifecycle(_ type:String) throws {
        let at = Int(Date().timeIntervalSince1970)
        var row:[String:Any] = ["type":type,"turn_id":turn,"started_at":at]
        if type == "turn_aborted" { row["completed_at"] = at; row["reason"] = "interrupted" }
        var data = try JSONSerialization.data(withJSONObject:["type":"event_msg","payload":row])
        data.append(10)
        if !FileManager.default.fileExists(atPath:file.path) { try data.write(to:file); return }
        let handle = try FileHandle(forWritingTo:file)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf:data)
    }
    func application() throws -> URL { binary }
    func running(at bundle:URL) throws -> DesktopProcess? {
        guard let process, process.isRunning else { return nil }
        return try DesktopProcess.current(pid:process.processIdentifier)
    }
    func close() {
        if let process, process.isRunning { process.terminate(); process.waitUntilExit() }
        process = nil
    }
    func quit(_ source:DesktopProcess, at bundle:URL) async throws {
        guard try running(at:bundle) == source else { throw DesktopSwitchError.processChanged }
        try lifecycle("turn_aborted")
        close()
    }
    func launch(at bundle:URL) async throws -> DesktopProcess {
        let child = Process()
        turn = UUID().uuidString.lowercased()
        child.executableURL = binary
        child.arguments = [script.path,mode,turn,"--disable-background-networking"]
        try child.run()
        process = child
        try await Task.sleep(for:.milliseconds(650))
        guard let desktop = try running(at:bundle) else { throw DesktopSwitchError.launchFailure }
        return desktop
    }
}

@main struct DesktopResumeWindowChecks {
    @MainActor static func main() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:home) }
        let fixture = try ResumeWindow(home:home,binary:URL(fileURLWithPath:CommandLine.arguments[1]))
        defer { fixture.close() }
        _ = try await fixture.launch(at:fixture.binary)
        try fixture.lifecycle("task_started")
        let controls = DesktopTaskContinuation.Controls(hasAccess:{ AXIsProcessTrusted() },press:{ process,id,verify in
            await activate(process,id,verify)
        })
        let service = DesktopTaskContinuation(home:home,controls:controls) { url,reopened in
            url.lastPathComponent == fixture.thread && (try? fixture.running(at:fixture.binary)) == reopened.process
        }
        let manager = DesktopAccountSwitch(lifecycle:fixture)
        var expected = ""
        for (i,mode) in ["foreground","background","minimized","slow","remount","instant"].enumerated() {
            fixture.mode = mode
            let target = i.isMultiple(of:2) ? "B":"A"
            var ticket:DesktopTaskContinuation.Pending?
            var requested = Date()
            let desktop = try await manager.perform(beforeQuit:{ process in
                ticket = await service.capture(login:fixture.login,process:process!)
                requested = .now
            },prepare:{
                DesktopActivationTransaction(activate:{
                    ticket = ticket?.afterQuit(requestedAt:requested)
                    try fixture.select(target)
                },verify:{ _ in precondition(fixture.account == target) },rollback:{})
            })
            let result = await service.resume(ticket!,login:fixture.login,desktop:desktop,automatically:true)
            let received = (try? String(contentsOf:home.appendingPathComponent("events"),encoding:.utf8)) ?? ""
            expected += mode + ":resume:1\n"
            guard result == (mode == "instant" ? .completed : .running) && received == expected else {
                throw DesktopSwitchError.recovery("Fixture \(mode) \(result) \(received)")
            }
            print("PASS \(mode) → \(target) focused ▶︎, one click, new execution in original thread")
        }
        fixture.close()
        fixture.mode = "changed"
        let desktop = try await fixture.launch(at:fixture.binary)
        try await Task.sleep(for:.milliseconds(800))
        let changed = await activate(desktop,fixture.thread,{ true })
        precondition(!changed)
        let events = try String(contentsOf:home.appendingPathComponent("events"),encoding:.utf8)
        precondition(events == expected)
        print("PASS changed button rejected, draft unchanged, zero ordinary messages")
    }

    @MainActor static func activate(_ process:DesktopProcess, _ id:String, _ verify:@Sendable () -> Bool) async -> Bool {
        guard let app = NSRunningApplication(processIdentifier:process.pid) else { return false }
        return await DesktopResumeControl.activate(in:app,threadID:id) {
            (try? DesktopProcess.current(pid:process.pid)) == process && verify()
        }
    }
}
