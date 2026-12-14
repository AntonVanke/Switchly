import AppKit
import ApplicationServices

@main
struct RemoteSteerChecks {
    typealias Control = DesktopQuestionControl

    private static let message = "1. 手机上发送后还在转圈\n2. **引导**带图任务\n" + String(repeating: "更多内容", count: 20)

    @MainActor
    static func main() async throws {
        precondition(Control.sessionIssue(["CGSSessionScreenIsLocked":true])?.contains("锁屏") == true)
        precondition(Control.sessionIssue([kCGSessionOnConsoleKey:false]) != nil)
        precondition(Control.sessionIssue([kCGSessionOnConsoleKey:true]) == nil)
        precondition(Control.sessionIssue(["CGSSessionScreenIsLocked":false]) == nil)
        let short = String(repeating: "图", count: 80)
        precondition(Control.queuePreview(short) == short)
        precondition(Control.queuePreview(short + "文") == String(short.prefix(79)) + "…")
        precondition(Control.queuePreview(" \n有图\t \n 也有文字 ") == "有图 也有文字")
        let preview = Control.queuePreview(message)
        let row = Control.previewLabel("预览排队消息 2：\(preview)")
        precondition(row?.position == 2 && row?.text == preview)
        precondition(Control.previewLabel("Preview queued message 11: note: one")?.text == "note: one")
        precondition(Control.previewLabel("任务 2：其他内容") == nil)
        precondition(Control.previewLabel("预览排队消息：内容") == nil)
        try imageReceiptChecks()
        print("Desktop queued message preview checks passed")
        if CommandLine.arguments.count == 2 { try await exerciseWindow(electron: CommandLine.arguments[1]) }
    }

    private static func imageReceiptChecks() throws {
        typealias Object = RemoteQueueEntry.Object
        let text: Object = ["type":"text","text":"检查两张截图"]
        let image: Object = ["type":"localImage","path":"a.png"]
        let image2: Object = ["type":"localImage","path":"b.png"]
        func entry(_ files: [Object]) -> RemoteQueueEntry {
            RemoteQueueEntry(["id":"row", "clientUserMessageId":"phone", "input":[text] + files])!
        }
        let pending = entry([image,image2])
        precondition(pending.isUnchanged(in: [pending]))
        precondition(!pending.isUnchanged(in: [entry([image2,image])]))
        precondition(!pending.isUnchanged(in: []))
        var row: Object = ["type":"userMessage","id":"new","content":[text,image]]
        precondition(!pending.confirmed(in: [row], after: [], allowText: true))
        row["content"] = [text,image,image2]
        precondition(!pending.confirmed(in: [row], after: []))
        precondition(pending.confirmed(in: [row], after: [], allowText: true))
        row["client_id"] = "different"
        precondition(!pending.confirmed(in: [row], after: [], allowText: true))
        row["client_id"] = "phone"
        precondition(pending.confirmed(in: [row], after: []))
        precondition(!pending.confirmed(in: [row], after: ["new"], allowText: true))
        let directory = URL(fileURLWithPath:"/tmp/SwitchlyAttachments/\(UUID().uuidString)")
        let doc = directory.appendingPathComponent("1-doc.pdf")
        let picture = directory.appendingPathComponent("1-截图.png")
        let note: Object = ["type":"text","text":"验证附件"]
        let attachment = RemoteUpload(file:doc).input
        precondition(RemoteQueueEntry.matches([attachment],text:"",files:[doc]))
        precondition(RemoteQueueEntry.matches([note,attachment],text:"验证附件",files:[doc]))
        precondition(RemoteQueueEntry.matches([note,attachment,image],text:"验证附件",files:[doc,picture]))
        precondition(!RemoteQueueEntry.matches([note,attachment],text:"验证附件",files:[doc,picture]))
        precondition(!RemoteQueueEntry.matches([attachment,attachment],text:"",files:[doc,picture]))
        precondition(!RemoteQueueEntry.matches([image],text:"",files:[doc]))
        precondition(!RemoteQueueEntry.matches([attachment],text:"",files:[directory.appendingPathComponent("1-other.pdf")]))
        precondition(RemoteUpload.displayName(URL(fileURLWithPath:"/tmp/1-doc.pdf")) == "1-doc.pdf")
        let wrapped: Object = ["type":"text","text":"# Files mentioned by the user:\n\n## 1-doc.pdf: \(doc.path)\n\n## My request:\n验证附件"]
        precondition(RemoteQueueEntry.matches([wrapped],text:"验证附件",files:[doc]))
        let fileRow = RemoteQueueEntry(["id":"doc","input":[note,attachment]])!
        let plainRow = RemoteQueueEntry(["id":"plain","input":[note]])!
        precondition(fileRow.previewText == "验证附件" && fileRow.previewText == plainRow.previewText)
        precondition((try? fileRow.position(in:[fileRow,plainRow])) == nil)
        precondition((try? fileRow.position(in:[fileRow])) == 1)
        precondition(RemoteQueueEntry(["id":"photo","input":[["type":"local_image"]]])!.hasImage)
        precondition(RemoteQueueEntry.matches([attachment,attachment],text:"",files:[doc,doc]))
        print("Queued image identity, delayed confirmation and changed attachments passed")
    }

    @MainActor
    private static func exerciseWindow(electron: String) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let thread = UUID().uuidString.lowercased()
        let page = """
        <!doctype html><meta charset="utf-8"><title>ready</title>
        <aside><button class="size-token-button-composer" onclick="document.title='wrong'">停止</button>
          <span>older</span><button>Steer</button><button>Delete queued message</button></aside>
        <main>
          <button onclick="document.title='unrelated'">停止</button>
          <div style="max-height:60px;overflow:auto">
            <section role="group"><div role="group" aria-label="Preview queued message 1: older">older</div>
              <button onclick="document.title='wrong'">Steer</button><button>Delete queued message</button></section>
            <section role="group"><img alt="图片附件" src="data:image/gif;base64,R0lGODlhAQABAAD/ACwAAAAAAQABAAACADs=">
              <div role="group" tabindex="0" aria-label="预览排队消息 2：\(Control.queuePreview(message))">
                <ol><li>手机上发送后还在转圈</li><li><strong>引导</strong>带图任务</li></ol>
              </div>
              <div><button aria-label="引导" onclick="document.title+='-steer'">引导</button><button>删除排队消息</button></div>
            </section>
            <section role="group"><img alt="图片附件" src="data:image/gif;base64,R0lGODlhAQABAAD/ACwAAAAAAQABAAACADs=">
              <div role="group" aria-label="预览排队消息 3：1 张图片">1 张图片</div><button>引导</button><button>删除排队消息</button>
            </section>
            <section role="group"><span>第一段</span><span>第二段</span><button>引导</button><button>撤回</button></section>
            <section role="group"><span>重复</span><button>引导</button><button>撤回</button></section>
            <section role="group"><span>重复</span><button>引导</button><button>撤回</button></section>
            <section role="group"><span>已禁用</span><button disabled>引导</button><button>撤回</button></section>
            <section role="group"><div role="group" aria-label="预览排队消息 8：图片加载中">图片加载中</div>
              <div><div><button id="loading" aria-label="引导" style="opacity:0" onclick="document.title='wrong'">
                <span>引导</span></button><button>删除排队消息</button></div></div>
            </section>
          </div>
          <footer><textarea>桌面草稿</textarea><button class="size-token-button-composer">引导</button>
          <button class="size-token-button-composer rounded-full"
            aria-label="停止" onclick="document.title+='-stop';this.disabled=true">■</button></footer>
        </main>
        <script>
          document.getElementById('loading').onclick=()=>document.title='wrong'
          new MutationObserver(()=>{
            if(document.title!=='ready-steer')return
            setTimeout(()=>{
              const old=document.getElementById('loading'), replacement=old.cloneNode(true)
              replacement.onclick=()=>document.title+='-image'
              old.replaceWith(replacement)
            },410)
          }).observe(document.querySelector('title'), {childList:true})
        </script>
        """
        let script = """
        const {app, BrowserWindow} = require('electron')
        app.setPath('userData', __dirname)
        app.dock?.hide()
        app.whenReady().then(() => {
          app.setAccessibilitySupportEnabled(true)
          const win = new BrowserWindow({show:false, skipTaskbar:true})
          win.on('ready-to-show', () => win.showInactive())
          win.loadFile(__dirname + '/fixture.html', {hash:'/local/\(thread)'})
          setTimeout(() => app.quit(), 10000)
        })
        """
        let entry = root.appendingPathComponent("fixture.cjs")
        try page.write(to: root.appendingPathComponent("fixture.html"), atomically: true, encoding: .utf8)
        try script.write(to: entry, atomically: true, encoding: .utf8)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: electron)
        process.arguments = [entry.path]
        try process.run()
        defer { if process.isRunning { process.terminate(); process.waitUntilExit() } }
        let owner = AXUIElementCreateApplication(process.processIdentifier)
        func title() -> String? {
            var windows: CFTypeRef?, title: CFTypeRef?
            AXUIElementCopyAttributeValue(owner, kAXWindowsAttribute as CFString, &windows)
            guard let window = (windows as? [AXUIElement])?.first else { return nil }
            AXUIElementCopyAttributeValue(window, kAXTitleAttribute as CFString, &title)
            return title as? String
        }
        for _ in 0..<80 {
            try await Task.sleep(for: .milliseconds(80))
            guard title() == "ready", let app = NSRunningApplication(processIdentifier: process.processIdentifier),
                  let web = Control.desktopArea(app, thread: thread) else { continue }
            precondition(!app.isActive)
            func matches(_ text: String, _ position: Int? = nil, image: Bool = false) -> Bool {
                Control.steerButton(in: web, text: text, hasAttachment: image, queuePosition: position) != nil
            }
            precondition(matches("older", 1))
            precondition(matches(message, 2, image: true))
            precondition(!matches(message, 1, image: true))
            precondition(matches("", 3, image: true))
            precondition(!matches("", 3))
            precondition(matches("第一段\n第二段"))
            precondition(!matches("重复") && !matches("已禁用") && !matches("第一段"))
            do {
                try await Control.steer(app, thread: thread, text: message, hasAttachment: true, queuePosition: 2) {
                    throw RemoteCodexError.disconnected
                }
                preconditionFailure("queue validation was skipped")
            } catch RemoteCodexError.disconnected {}
            let action = try await Control.steer(app, thread: thread, text: message, hasAttachment: true, queuePosition: 2) {}
            precondition(action == .success)
            let imageAction = try await Control.steer(app, thread: thread, text: "图片加载中", hasAttachment: true, queuePosition: 8) {}
            precondition(imageAction == .success)
            try await Control.stop(app, thread: thread) {}
            try await Task.sleep(for: .milliseconds(150))
            precondition(title() == "ready-steer-image-stop" && !app.isActive)
            do {
                try await Control.stop(app, thread: thread) {}
                preconditionFailure("pressed disabled or unrelated stop")
            } catch RemoteCodexError.detail {}
            print("Background desktop queue and stop checks passed")
            return
        }
        throw RemoteCodexError.timeout
    }
}
