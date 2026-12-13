import Foundation
import ImageIO
import SQLite3

@main
struct RemoteCodexChecks {
    typealias Object = [String: Any]
    static let thread = "663cec59-df30-4336-a7ab-6a0e641f0083"
    static let turn = "a0e74887-de10-447c-b606-85390e88b219"

    static func fakeService() throws {
        func write(_ obj: Object) throws {
            try FileHandle.standardOutput.write(contentsOf: JSONSerialization.data(withJSONObject: obj) + [10])
        }
        let t: Object = ["id": thread, "name": "示例会话", "cwd": "/sample", "projectId": "example",
                         "status": ["type": "idle"], "updatedAt": 1_780_000_000]
        let local = FileManager.default.fileExists(atPath: "standalone")
        if local, CommandLine.arguments.contains("proxy") { return }
        var subscribed = false
        var sent = false
        var queued: [Object] = []
        var queueStarted = false
        let resume = FileManager.default.fileExists(atPath:"paused")
        let fixture = FileManager.default.fileExists(atPath: "state_5.sqlite")
        func open() -> Bool { FileManager.default.fileExists(atPath: "active-fixture") }
        while let line = readLine() {
            let msg = try JSONSerialization.jsonObject(with: Data(line.utf8)) as! Object
            let p = msg["params"] as? Object ?? [:]
            if let response = msg["result"] as? Object {
                if msg["id"] as? String == "q1" {
                    let pairs = response["answers"] as! Object
                    precondition((pairs["choice"] as? [String:[String]])?["answers"] == ["30 天"])
                    var approval: Object = ["threadId": thread, "turnId": turn, "command": "echo test",
                                            "availableDecisions": ["accept", "acceptForSession", "decline"]]
                    approval["itemId"] = "approval"
                    try write(["method": "item/commandExecution/requestApproval", "id": 42, "params": approval])
                } else {
                    precondition(msg["id"] as? Int == 42 && response["decision"] as? String == "decline")
                    let params: Object = ["threadId": thread, "turn": ["id": turn, "status": "completed"]]
                    try write(["method": "turn/completed", "params": params])
                }
                continue
            }
            guard let id = msg["id"] as? Int, let method = msg["method"] as? String else { continue }
            var result: Object = [:]
            switch method {
            case "initialize": break
            case "project/list": result = ["data": [["id": "example", "name": "测试项目"]]]
            case "thread/list": result = ["data": [t], "nextCursor": "more"]
            case "thread/start", "thread/read", "thread/resume":
                if method == "thread/resume", FileManager.default.fileExists(atPath: "writer") {
                    try write(["id":id,"error":["code":-32600,"message":"thread \(thread) already has an active writer"]])
                    continue
                }
                if method != "thread/read", local {
                    precondition((p["config"] as? [String: Int])?["thread_unload_delay_secs"] == 0)
                    precondition(!subscribed)
                    subscribed = true
                }
                if method == "thread/start" {
                    let safeRoot = FileManager.default.urls(for:.applicationSupportDirectory, in:.userDomainMask)[0]
                        .appendingPathComponent("Switchly/Chats", isDirectory:true)
                    precondition(p["cwd"] as? String == safeRoot.path)
                }
                var copy = t
                if open() { copy["status"] = ["type": "active"] }
                result = ["thread": copy]
            case "thread/queue/add":
                let key = p["clientUserMessageId"] as! String
                precondition(UUID(uuidString:key) != nil && p["threadId"] as? String == thread)
                let row: Object = ["clientUserMessageId":key, "id":"queued-" + key, "input":p["input"]!]
                queued.append(row)
                result = ["queuedSubmission":row]
            case "thread/queue/delete":
                let before = queued.count
                queued.removeAll { $0["id"] as? String == p["queuedSubmissionId"] as? String }
                result = ["deleted":queued.count < before]
            case "thread/queue/update":
                let index = queued.firstIndex { $0["id"] as? String == p["queuedSubmissionId"] as? String }!
                let old = queued[index]["input"] as! [Object]
                let new = p["input"] as! [Object]
                precondition((Array(new.dropFirst()) as NSArray).isEqual(to: Array(old.dropFirst())))
                queued[index]["input"] = new
                result = ["queuedSubmission":queued[index]]
            case "thread/queue/reorder":
                let order = p["queuedSubmissionIds"] as! [String]
                precondition(order.count == queued.count)
                queued = order.map { id in queued.first { $0["id"] as? String == id }! }
            case "thread/settings/update":
                precondition(p["effort"] as? String == "max")
                if FileManager.default.fileExists(atPath:"writer") {
                    try write(["id":id,"error":["code":-32600,"message":"external writer"]])
                    continue
                }
            case "thread/queue/list":
                if let flag = try? String(contentsOfFile: "queue-state", encoding: .utf8), flag.hasPrefix("paged") {
                    if p["cursor"] == nil {
                        result = ["data":[["id":"from-desktop"]],"nextCursor":"pending"]
                    } else {
                        precondition(p["cursor"] as? String == "pending")
                        if flag == "paged-gone" { queued.removeAll() }
                        result = ["data":queued]
                    }
                    break
                }
                if subscribed, !queued.isEmpty {
                    precondition(!queueStarted)
                    queueStarted = true
                    queued.removeFirst()
                    try write(["id":id,"result":["data":queued]])
                    Thread.sleep(forTimeInterval: 0.08)
                    try write(["method":"turn/started","params":["threadId":thread,"turn":["id":turn]]])
                    sent = true
                    continue
                }
                result = ["data":queued]
            case "thread/unsubscribe":
                precondition(local && subscribed && p["threadId"] as? String == thread)
                subscribed = false
                queueStarted = false
                try write(["id": id, "result": ["status": "unsubscribed"]])
                try write(["method": "thread/closed", "params": ["threadId": thread]])
                try Data().write(to: URL(fileURLWithPath: "released"))
                continue
            case "thread/turns/list" where resume:
                result = ["data":[["id":"paused", "status":"interrupted"]]]
            case "thread/turns/list":
                result = ["data": [["id": fixture ? turn : "old", "status": open() ? "inProgress" : "completed"]]]
            case "thread/items/list" where FileManager.default.fileExists(atPath:"async-question"):
                let question: Object = ["id":"call_service", "type":"agentMessage", "text":"", "delivery":"async",
                    "questions":[["title":"选择设备？","options":["手机","平板"]] as Object,
                                 ["title":"哪个方向？","options":["左侧","右侧"]] as Object,["title":"补充说明"]]]
                result = ["data":[["turnId":"old","item":question] as Object]]
            case "thread/items/list":
                var rows: [Object] = [
                    ["type": "agentMessage", "id": "1", "text": "示例回答", "memoryCitation": "hidden"],
                    ["type": "reasoning", "id": "2", "content": ["hidden"], "summary": ["hidden"]],
                    ["type": "userMessage", "id": "3", "content": [["type": "text", "text": "示例提问"]]]
                ]
                if let flag = try? String(contentsOfFile: "queue-state", encoding: .utf8), flag == "delivered",
                   let clientID = queued.first?["clientUserMessageId"] as? String {
                    rows.insert(["type":"userMessage", "id":"delivered", "clientId":clientID, "content":[["type":"text", "text":"示例提问"]]], at:0)
                    queued.removeAll()
                }
                result = ["data": rows.map { ["item": $0] }, "nextCursor": "previous"]
            case "model/list":
                let model: Object = ["model": "sample", "displayName": "示例模型",
                                     "supportedReasoningEfforts": [["reasoningEffort": "high"]], "additionalSpeedTiers": ["fast"]]
                result = ["data": [model]]
            case "plugin/installed":
                let plugin: Object = ["id": "demo", "name": "demo", "installed": true, "enabled": true]
                result = ["marketplaces": [["plugins": [plugin]]]]
            case "app/installed":
                result = ["apps":[["id":"app1","runtimeName":"app","callable":true] as Object,
                                  ["id":"app2","runtimeName":"disabled","callable":false] as Object]]
            case "skills/list":
                precondition((p["cwds"] as? [String])?.count == 1)
                let skill: Object = ["name":"create","description":"创建表格","enabled":true,"path":"/private/fixture"]
                var skills = [skill]
                if p["cwds"] as? [String] == ["/sample"] {
                    skills.append(["name":"only-this-repo","path":"/sample/.agents/skills/local/SKILL.md","enabled":true])
                }
                result = ["data":[["skills":skills]]]
            case "collaborationMode/list": result = ["data":[["mode":"plan"]]]
            case "mcpServerStatus/list":
                let tools: [String:Object] = [
                    "calendar":["description":"测试", "_meta":["connector_id":"app1","connector_name":"日历","connector_description":"日程"]],
                    "offline":["_meta":["connector_id":"app2"]], "sum":["description":"求和"]
                ]
                result = ["data":[["name":"demo","tools":tools] as Object]]
            case "turn/start" where local && !fixture:
                precondition(subscribed)
                if resume { precondition((p["input"] as? [Object])?.isEmpty == true) }
                if !sent {
                    sent = true
                    try write(["id":id, "result":["turn":["id":turn]]])
                    try write(["method":"turn/started","params":["threadId":thread,"turn":["id":turn]]])
                } else {
                    try write(["id": id, "error": ["code": -32600, "message": "fixture"]])
                }
                continue
            case "turn/interrupt" where local:
                precondition(subscribed && sent)
                try write(["id":id,"result":Object()])
                try write(["method":"turn/completed","params":["threadId":thread,"turn":["id":turn,"status":"interrupted"]]])
                continue
            case "turn/steer" where FileManager.default.fileExists(atPath:"async-question"):
                let replies = RemoteCodexContent.questionReplies(["type":"userMessage","content":p["input"]!])
                precondition(!sent && open() && p["expectedTurnId"] as? String == "old")
                precondition(replies?.map(\.text) == ["手机","右侧\n从屏幕看","你好🙂\n第三题"])
                precondition(replies?.allSatisfy { $0.call == "call_service" } == true)
                sent = true
                result = ["turnId":"old"]
            case "turn/start" where fixture, "turn/steer" where fixture:
                if fixture {
                    let input = (p["input"] as! [Object])[0]
                    let replies = RemoteCodexContent.questionReplies(["type":"userMessage","content":[input]])
                    precondition(!sent && replies?.first?.call == "call_fixture" && replies?.first?.text == "手机")
                    precondition(open() && method == "turn/steer" && p["expectedTurnId"] as? String == turn)
                    sent = true
                    if local {
                        precondition(subscribed)
                        try write(["method":"turn/completed","params":["threadId":thread,"turn":["id":turn,"status":"completed"]]])
                    }
                    try write(["id":id, "result":["turn":["id":turn]]])
                    continue
                }
            case "turn/start":
                precondition((p["collaborationMode"] as? Object)?["mode"] as? String == "plan")
                precondition(!sent && p["model"] as? String == "sample" && p["serviceTierForTurn"] as? String == "fast")
                let inputs = p["input"] as! [Object]
                precondition(inputs.count == 3 && inputs[1]["path"] as? String == "plugin://demo")
                let image = inputs[2]["url"] as? String
                precondition(image == "data:image/png;base64,dGVzdA==")
                sent = true
                result = ["turn": ["id": turn]]
            case "turn/steer":
                precondition(p["expectedTurnId"] as? String == turn && p["clientUserMessageId"] is String)
                precondition(!queued.contains { $0["clientUserMessageId"] as? String == p["clientUserMessageId"] as? String })
                result = ["turnId": turn]
            default: preconditionFailure()
            }
            try write(["id": id, "result": result])
            if method == "turn/start" {
                let question: Object = ["id": "choice", "question": "统计范围", "options": [["label": "30 天"]]]
                var q: Object = ["threadId": thread, "turnId": turn, "questions": [question], "itemId": "prompt"]
                try write(["method": "item/tool/requestUserInput", "id": "q1", "params": q])
                q["questions"] = [["id": "secret", "isSecret": true, "question": "hidden"]]
                try write(["method": "item/tool/requestUserInput", "id": "q2", "params": q])
            }
        }
    }

    @MainActor
    static func main() async throws {
        if CommandLine.arguments.dropFirst().first == "app-server" { try fakeService(); return }
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: scratch) }
        var events: [Object] = []
        let bridge = RemoteCodex(program: URL(fileURLWithPath: CommandLine.arguments[0]), home: scratch) { events.append($0) }
        defer { bridge.stop() }
        func call(_ method: String, _ params: Object = [:]) async throws -> Object {
            try await bridge.handle(["method": method, "params": params])
        }
        func request(_ kind: String) async throws -> String {
            for _ in 0..<100 {
                if let item = events.compactMap({ $0["item"] as? Object }).first(where: { $0["kind"] as? String == kind }) {
                    return item["requestId"] as! String
                }
                try await Task.sleep(for: .milliseconds(10))
            }
            throw RemoteCodexError.timeout
        }
        let list = try await call("threads")
        precondition((list["threads"] as? [Object])?.first?["project"] as? String == "测试项目")
        precondition(list["canPrefetch"] as? Bool == true)
        let warm = try await call("thread", ["threadId":thread,"prefetch":true])
        precondition((warm["items"] as? [Object])?.count == 2 && warm["canSteer"] == nil && warm["turnId"] == nil)
        let history = try await call("thread", ["threadId": thread])
        let items = history["items"] as! [Object]
        precondition(items.count == 2 && items[0]["kind"] as? String == "user" && history["cursor"] as? String == "previous")
        precondition(!String(describing: history).contains("hidden"))
        let quick = try await call("options", ["modelsOnly":true])
        precondition(quick["tools"] == nil)
        let menu = try await call("options")
        let entries = menu["tools"] as! [[String:String]]
        let skill = entries.first { $0["category"] == "skill" }!
        precondition(skill["description"] == "创建表格" && !String(describing:menu).contains("/private/fixture"))
        precondition(!entries.contains { $0["name"] == "only-this-repo" || $0["name"] == "offline" })
        precondition(entries.contains { $0["category"] == "app" && $0["name"] == "日历" && $0["description"] == "日程" })
        precondition(entries.contains { $0["category"] == "mcp" && $0["name"] == "sum" && $0["server"] == "demo" })
        let scoped = try await call("options", ["threadId":thread])
        let scopedEntries = scoped["tools"] as! [[String:String]]
        let projectTool = scopedEntries.first { $0["name"] == "only-this-repo" }!
        precondition(!String(describing:scoped).contains("/sample/.agents"))
        do {
            _ = try await call("options", ["cwd":"/sample/../other"])
            preconditionFailure("Do not accept a phone-supplied directory outside the workspace list")
        } catch RemoteCodexError.detail {}
        do {
            _ = try await call("send", ["tool":projectTool["id"]!, "text":"wrong scope"])
            preconditionFailure("Project-only skills must not leak into new non-project threads")
        } catch RemoteCodexError.detail {}
        let servers = try await call("servers")
        precondition((servers["servers"] as? [Object])?.count == 1)
        let started = try await call("send", [
            "threadId": thread, "plan":true, "text": "开始", "model": "sample", "depth": "high", "fast": true,
            "files": [["name": "photo.png", "data": "dGVzdA=="]], "tool": "plugin://demo"
        ])
        precondition(started["turnId"] as? String == turn)
        let answer: Object = ["threadId": thread, "requestId": try await request("question"),
                              "answers": ["choice": ["30 天"]]]
        _ = try await call("answer", answer)
        do { _ = try await call("answer", answer); preconditionFailure() } catch RemoteCodexError.detail {}
        var decision: Object = ["threadId": thread, "requestId": try await request("approval"), "decision": "acceptForSession"]
        do { _ = try await call("answer", decision); preconditionFailure() } catch RemoteCodexError.detail {}
        do {
            _ = try await call("send", ["threadId":thread, "text":"过期", "mode":"steer", "expectedTurnId":"old"])
            preconditionFailure()
        } catch RemoteCodexError.detail {}
        let guided = try await call("send", ["threadId":thread, "text":"补充", "mode":"steer", "expectedTurnId":turn])
        precondition(guided["steered"] as? Bool == true && guided["turnId"] as? String == turn)
        decision["decision"] = "decline"
        _ = try await call("answer", decision)
        for _ in 0..<100 where events.last?["state"] as? String != "idle" {
            try await Task.sleep(for: .milliseconds(10))
        }
        precondition(events.last?["state"] as? String == "idle")
        precondition(!String(describing: events).contains("hidden"))
        let files = try RemoteCodexContent.attachmentInputs([["name": "../../文档.txt", "data": "dGVzdA=="]], root: scratch)
        let path = (files[0]["text"] as! String).dropFirst("\n附件路径 ".count)
        let url = URL(fileURLWithPath: String(path))
        precondition(url.deletingLastPathComponent().deletingLastPathComponent().path == scratch.path)
        let bytes = try Data(contentsOf: url)
        precondition(bytes == Data("test".utf8))
        try activityMetadata()
        try await media(scratch)
        try await missingScreenshots(scratch)
        try await uploadFixture(scratch)
        try await releaseFixture(scratch)
        try await continueFixture(scratch)
        try await queueFixture(scratch)
        try groupedReplies()
        try terminalQuestions()
        try await serviceQuestions(scratch)
        try await desktopFixture(scratch, active: false)
        try await desktopFixture(scratch, active: true)
        print("RemoteCodex synthetic checks passed")
    }

    private static func groupedReplies() throws {
        typealias Content = RemoteCodexContent
        let questions: [Object] = [
            ["id": "0", "question": "设备？", "options": [["label": "手机"], ["label": "Mac"]]],
            ["id": "1", "question": "操作？", "options": [["label": "发送"], ["label": "查看"]]]
        ]
        let replies = try Content.replies(questions: questions, answers: ["1": ["发送", "带图片"], "0": ["手机"]])
        precondition(replies.map(\.text) == ["手机", "发送\n带图片"])
        precondition(replies.map(\.isOption) == [true, false])
        func message(_ call: String, _ values: [Content.Reply]) throws -> Object {
            let text = try Content.replyText(call: call, replies: values)
            return ["type": "userMessage", "content": [["type": "text", "text": text]]]
        }
        let valid = try message("call_cards", replies)
        let other = try message("call_other", replies)
        let partial = try message("call_cards", [replies[0]])
        let swapped = try message("call_cards", replies.reversed())
        precondition(Content.received(replies, call: "call_cards", in: [other, valid]))
        precondition(!Content.received(replies, call: "call_cards", in: [partial, partial, other]))
        precondition(!Content.received(replies, call: "call_cards", in: [swapped]))
        for invalid in [["0": ["手机"]], ["0": [""], "1": ["发送"]], ["0": ["其他", "备注"], "1": ["发送"]]] {
            do { _ = try Content.replies(questions: questions, answers: invalid); preconditionFailure() }
            catch RemoteCodexError.detail {}
        }
    }

    @MainActor private static func waitForRelease(in folder: URL) async throws {
        let marker = folder.appendingPathComponent("released")
        for _ in 0..<100 {
            if FileManager.default.fileExists(atPath: marker.path) {
                try FileManager.default.removeItem(at: marker)
                return
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw RemoteCodexError.timeout
    }

    @MainActor private static func releaseFixture(_ root: URL) async throws {
        let folder = root.appendingPathComponent("release")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data().write(to: folder.appendingPathComponent("standalone"))
        let bridge = RemoteCodex(program: URL(fileURLWithPath: CommandLine.arguments[0]), home: folder) { _ in }
        defer { bridge.stop() }
        _ = try await bridge.handle(["method":"send", "params":["text":"first"]])
        precondition(!bridge.sharedDaemon && bridge.hasStandaloneWork)
        _ = try await bridge.handle(["method":"thread", "params":["threadId":thread]])
        precondition(!FileManager.default.fileExists(atPath: folder.appendingPathComponent("released").path))
        _ = try await bridge.handle(["method":"stop", "params":["threadId":thread,"turnId":turn]])
        try await waitForRelease(in: folder)
        precondition(!bridge.hasStandaloneWork)
        do {
            _ = try await bridge.handle(["method":"send", "params":["threadId":thread, "text":"second"]])
            preconditionFailure()
        } catch RemoteCodexError.rpc(-32600) {}
        try await waitForRelease(in: folder)
    }

    @MainActor private static func continueFixture(_ root: URL) async throws {
        let folder = root.appendingPathComponent("resume")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for name in ["standalone", "paused"] { try Data().write(to: folder.appendingPathComponent(name)) }
        let bridge = RemoteCodex(program: URL(fileURLWithPath: CommandLine.arguments[0]), home: folder) { _ in }
        defer { bridge.stop() }
        func resume(_ expected: String) async throws -> Object {
            try await bridge.handle(["method":"continueTask","params":["threadId":thread,"expectedTurnId":expected]])
        }
        do { _ = try await resume("stale"); preconditionFailure() } catch RemoteCodexError.detail {}
        let result = try await resume("paused")
        precondition(result["continued"] as? Bool == true && result["turnId"] as? String == turn)
        do { _ = try await resume("paused"); preconditionFailure() } catch RemoteCodexError.detail {}
        _ = try await bridge.handle(["method":"stop", "params":["threadId":thread,"turnId":turn]])
        try await waitForRelease(in: folder)
        print("Paused task continued without a message, stale and duplicate requests rejected")
    }

    @MainActor private static func queueFixture(_ root: URL) async throws {
        let folder = root.appendingPathComponent("queue")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let writer = folder.appendingPathComponent("writer")
        try Data().write(to: writer)
        try Data().write(to: folder.appendingPathComponent("standalone"))
        let bridge = RemoteCodex(program: URL(fileURLWithPath: CommandLine.arguments[0]), home: folder) { _ in }
        defer { bridge.stop() }
        func call(_ method: String, _ params: Object = [:]) async throws -> Object {
            var body = params
            body["threadId"] = thread
            return try await bridge.handle(["method":method,"params":body])
        }
        let blocked = try await call("send", ["text":"补充", "queueSupported":true])
        precondition(blocked["occupied"] as? Bool == true)
        let initial = try await call("thread")
        precondition(initial["canQueue"] as? Bool == true && initial["queued"] == nil)
        precondition(initial["sendReceipts"] as? Bool == true)
        do {
            _ = try await call("enqueue", ["mode":"follow", "text":"不得自动以错误档位运行", "model":"gpt-6.3-astra", "depth":"persistent"])
            preconditionFailure("An external writer must not inherit disabled")
        } catch RemoteCodexError.detail(let message) { precondition(message.contains("Astra")) }
        let follow = try await call("send", ["text":"补充","queueSupported":true,"mode":"follow"])
        guard let token = follow["queued"] as? String, follow["occupied"] == nil else {
            print("FAIL: a completed conversation kept open on desktop still needs two sends")
            exit(1)
        }
        let page = try await call("thread")
        precondition(page["queued"] as? [String] == [token])
        do {
            _ = try await call("queued", ["token":"other", "action":"cancel"])
            preconditionFailure()
        } catch RemoteCodexError.detail {}
        let cancelled = try await call("queued", ["token":token, "action":"cancel"])
        precondition(cancelled["cancelled"] as? Bool == true)
        let client = UUID().uuidString.lowercased()
        let firstToken = try await call("enqueue", ["text":"第一条", "clientMessageId":client,
            "files":[["name":"pic.png","data":"dGVzdA=="]]])["queued"] as! String
        precondition(firstToken == "queued-" + client)
        let secondToken = try await call("enqueue", ["text":"第二条"])["queued"] as! String
        let edit: Object = ["token":firstToken, "action":"edit", "expectedText":"第一条", "text":"更新后"]
        _ = try await call("queued", edit)
        do { _ = try await call("queued", edit); preconditionFailure() } catch RemoteCodexError.detail {}
        let reorder: Object = ["token":secondToken,"action":"reorder","direction":"up","order":[firstToken,secondToken]]
        _ = try await call("queued", reorder)
        do { _ = try await call("queued", reorder); preconditionFailure() } catch RemoteCodexError.detail {}
        let rows = try await call("thread")["queueItems"] as! [Object]
        precondition(rows.compactMap { $0["text"] as? String } == ["第二条","更新后"])
        precondition(rows.allSatisfy { $0["canReorder"] as? Bool == true && $0["canEdit"] as? Bool == true })
        bridge.turns[thread] = turn
        do {
            _ = try await call("queued", ["token":firstToken, "action":"steer", "expectedTurnId":"stale"])
            preconditionFailure()
        } catch RemoteCodexError.detail {}
        let promoted = try await call("queued", ["token":firstToken, "action":"steer", "expectedTurnId":turn])
        precondition(promoted["steered"] as? Bool == true)
        bridge.turns[thread] = nil
        _ = try await call("queued", ["token":secondToken,"action":"cancel"])
        let entry = RemoteQueueEntry(["id":"entry","clientUserMessageId":client,
                                      "input":[["type":"text","text":"同一段文字"]]])!
        let position = try entry.position(in:[entry])
        precondition(position == 1)
        let other = RemoteQueueEntry(["id":"different", "clientUserMessageId":"other", "input":entry.inputs])!
        precondition((try? entry.position(in:[other,entry])) == nil)
        var row: Object = ["id":"new","type":"userMessage","content":entry.inputs,"clientId":"other"]
        precondition(!entry.confirmed(in:[row],after:[],allowText:true))
        row["clientId"] = nil
        precondition(!entry.confirmed(in:[row],after:[]))
        precondition(entry.confirmed(in:[row],after:[],allowText:true))
        row["clientId"] = client
        precondition(entry.confirmed(in:[row],after:[]))
        precondition(!entry.confirmed(in:[row],after:["new"],allowText:true))
        print("Queue ownership, edit, reorder, promotion and client receipts passed")
        let state = folder.appendingPathComponent("queue-state")
        let next = try await call("enqueue", ["text":"示例提问"])["queued"] as! String
        try Data("paged".utf8).write(to: state)
        let second = try await call("thread")
        precondition(second["queued"] as? [String] == [next], "Keep an identical message on a later queue page")
        try Data("paged-gone".utf8).write(to: state)
        let gone = try await call("thread")
        precondition(gone["queued"] == nil, "Drop a message when all queue pages exclude it")
        _ = try await call("enqueue", ["text":"示例提问"])
        try Data("delivered".utf8).write(to: state)
        let delivered = try await call("thread")
        precondition(delivered["queued"] == nil, "A delivered clientId wins over an old queue snapshot")
        try FileManager.default.removeItem(at: state)
        let pending = try await call("enqueue", ["text":"执行"])["queued"] as! String
        try FileManager.default.removeItem(at: writer)
        _ = try await call("queued", ["token":pending,"action":"start"])
        precondition(bridge.hasStandaloneWork)
        _ = try await call("stop", ["turnId":turn])
        try await waitForRelease(in: folder)
        let finished = try await call("thread")
        precondition(!bridge.hasStandaloneWork && finished["queued"] == nil)
        _ = try await call("enqueue", ["text":"跟随", "mode":"follow"])
        for _ in 0..<70 where bridge.turns[thread] == nil { try await Task.sleep(for: .milliseconds(50)) }
        precondition(bridge.turns[thread] == turn, "follow did not start after the desktop released the chat")
        _ = try await call("stop", ["turnId":turn])
        try await waitForRelease(in: folder)
    }

    private static func uploadFixture(_ root: URL) async throws {
        let store = RemoteUploads(root: root.appendingPathComponent("attachments"))
        let chunk = Data(repeating: 93, count: 512 * 1024)
        let file = try await store.begin(device: "a", name: "../图片/项目.zip", size: 18 * chunk.count)
        let other = await store.offset(file, device: "b")
        precondition(other == nil)
        for index in 0..<18 {
            let offset = await store.offset(file, device: "a")!
            precondition(offset == index * chunk.count)
            let wrong = try? await store.append(file, device: "b", offset: offset, data: "YQ==")
            let incomplete = try? await store.resolve([file], device: "a")
            precondition(wrong == nil && incomplete == nil)
            let count = try await store.append(file, device: "a", offset: offset, data: chunk.base64EncodedString())
            precondition(count == offset + chunk.count)
        }
        var keys = [file]
        for n in 0..<19 {
            keys.append(try await store.begin(device: "a", name: "\(n).bin", size: 0))
        }
        let denied = try? await store.resolve(keys, device: "b")
        precondition(denied == nil)
        let list = try await store.resolve(keys, device: "a")
        let bytes = try Data(contentsOf: list[0].file)
        precondition(bytes == Data(repeating: 93, count: 18 * chunk.count))
        precondition(list.count == 20 && list[0].file.lastPathComponent == "1-项目.zip")
        await store.release("a")
        let lost = await store.offset(file, device: "a")
        precondition(lost == nil && FileManager.default.fileExists(atPath: list[0].file.path))
        print("Chunked uploads, resume, isolation and 20 attachments passed")
    }

    @MainActor private static func missingScreenshots(_ root: URL) async throws {
        let home = root.appendingPathComponent("photos")
        let sessions = home.appendingPathComponent("sessions")
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        let file = sessions.appendingPathComponent("rollout-test-\(thread).jsonl")
        var db: OpaquePointer?
        precondition(sqlite3_open(home.appendingPathComponent("state_5.sqlite").path, &db) == SQLITE_OK)
        defer { sqlite3_close(db) }
        let sql = """
        CREATE TABLE threads(id,rollout_path,originator,thread_source,archived);
        INSERT INTO threads VALUES('\(thread)','\(file.path.replacingOccurrences(of: "'", with: "''"))','Codex Desktop','user',0);
        """
        precondition(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
        let image = try Data(contentsOf: URL(fileURLWithPath: "Remote/web/public/icon-192.png"))
        let uri = "data:image/png;base64," + image.base64EncodedString()
        let content: [Object] = [["type":"input_image","image_url":"data:image/png;base64,YQ=="],
                                  ["type":"input_image","image_url":uri]]
        let attachments: [Object] = [["type":"image","fileId":"expired"],
                                      ["type":"local_image","path":home.appendingPathComponent("deleted.png").path]]
        let payload: Object = ["type":"message","role":"user","content":content]
        let event: Object = ["type":"item_completed","item":["type":"UserMessage","id":"msg-photo","content":attachments]]
        let next = try JSONSerialization.data(withJSONObject:["type":"event_msg","payload":event]) + [10]
        let preceding = try JSONSerialization.data(withJSONObject:["type":"response_item","payload":payload]) + [10]
        try (Data(repeating:32,count:2_100_000) + [10] + preceding + next).write(to:file)
        let res = RemoteCodexResources(home:home)
        func token(_ id:String) -> String {
            let message = RemoteCodexContent.userMessage(["content":attachments], id:id, thread:thread, resources:res)[0]
            return (message["attachments"] as! [Object])[1]["resource"] as! String
        }
        let key = token("msg-photo")
        let result = try? await res.fetch(["threadId":thread,"key":key,"full":true])
        guard result?["src"] as? String == uri else {
            print("FAIL: original screenshot disappeared after macOS cleaned up the temporary file")
            exit(1)
        }
        let localCopy = home.appendingPathComponent("deleted.png")
        let higher = try Data(contentsOf: URL(fileURLWithPath:"Remote/web/public/icon-512.png"))
        try higher.write(to: localCopy)
        let recovered = try await res.fetch(["threadId":thread,"key":key,"full":true,"imageParts":true])
        precondition(recovered["src"] as? String == "data:image/png;base64," + higher.base64EncodedString(),
                     "Prefer the matching local original over a lower-resolution saved preview")
        let white = CGContext(data:nil, width:512, height:512, bitsPerComponent:8, bytesPerRow:2048,
                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue)!
        white.setFillColor(gray:1,alpha:1)
        white.fill(CGRect(x:0,y:0,width:512,height:512))
        let replaced = CGImageDestinationCreateWithURL(localCopy as CFURL, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(replaced,white.makeImage()!,nil)
        precondition(CGImageDestinationFinalize(replaced))
        let originalOnly = try await res.fetch(["threadId":thread,"key":key,"full":true,"imageParts":true])
        precondition(originalOnly["src"] as? String == uri, "A different image at the same location must not replace the archive")
        try FileManager.default.removeItem(at:localCopy)
        let unrelated = try? await res.fetch(["threadId":UUID().uuidString,"key":key])
        let wrong = try? await res.fetch(["threadId":thread,"key":token("unrelated")])
        precondition(unrelated == nil && wrong == nil)
        var timeline = DesktopTimeline()
        var lines = Data()
        func append(_ item: Object) throws {
            let row: Object = ["type":"event_msg","payload":["type":"item_completed","item":item] as Object]
            let line = try JSONSerialization.data(withJSONObject:row)
            lines.append(line); lines.append(10)
            timeline.consume(line, end: UInt64(lines.count))
        }
        try append(["type":"ImageView","path":"/missing/a.png","id":"v1"])
        try append(["type":"CommandExecution","id":"cmd","command":"pwd"])
        try append(["type":"ImageView","path":"/missing/b.png","id":"v2"])
        let output: Object = ["type":"custom_tool_call_output","output":[content[1],content[1]]]
        lines.append(try JSONSerialization.data(withJSONObject:["type":"response_item","payload":output] as Object))
        lines.append(10)
        for i in 1...3 {
            try append(["type":"Extension","id":"gen\(i)","kind":"image_gen.generation","result":image.base64EncodedString()])
        }
        let writer = try FileHandle(forWritingTo:file)
        try writer.seekToEnd(); try writer.write(contentsOf:lines); try writer.close()
        let rows = RemoteCodexContent.transcript(timeline.items,thread:thread,resources:res)
        let images = rows.filter { $0["resource"] != nil }
        precondition(images.compactMap { $0["id"] as? String } == ["v1","v2","gen1","gen2","gen3"])
        for row in images {
            let picture = try await res.fetch(["threadId":thread,"key":row["resource"]!,"full":true])
            precondition(picture["src"] as? String == uri)
        }
        print("Embedded image recovery, chronological image groups and thread isolation passed")
    }

    @MainActor static func serviceQuestions(_ root: URL) async throws {
        let folder = root.appendingPathComponent("remote-question")
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        try Data().write(to:folder.appendingPathComponent("async-question"))
        let active = folder.appendingPathComponent("active-fixture")
        let bridge = RemoteCodex(program:URL(fileURLWithPath:CommandLine.arguments[0]),home:folder) { _ in }
        defer { bridge.stop() }
        func page() async throws -> Object {
            try await bridge.handle(["method":"thread","params":["threadId":thread]])
        }
        func verifyClosed(_ reply: Object) {
            let items = reply["items"] as! [Object]
            precondition(reply["state"] as? String == "idle" && bridge.cards.isEmpty)
            precondition((items.first?["questions"] as? [Object])?.count == 3 && items.first?["requestId"] == nil)
        }
        verifyClosed(try await page())
        try Data().write(to:active)
        let pending = try await page()
        precondition(pending["state"] as? String == "waiting" && bridge.cards.count == 1)
        let message: Object = ["method":"answer","params":["threadId":thread, "requestId":thread+"/call_service",
            "answers":["0":["手机"],"1":["右侧","从屏幕看"],"2":["你好🙂\n第三题"]]] as Object]
        let second = RemoteCodex(program:URL(fileURLWithPath:CommandLine.arguments[0]),home:folder) { _ in }
        defer { second.stop() }
        _ = try await second.handle(["method":"thread","params":["threadId":thread]])
        _ = try await second.handle(message)
        precondition(second.cards.isEmpty)
        do { _ = try await second.handle(message); preconditionFailure() } catch RemoteCodexError.detail {}
        try FileManager.default.removeItem(at:active)
        do { _ = try await bridge.handle(message); preconditionFailure() } catch RemoteCodexError.detail {}
        bridge.liveState[thread] = "waiting"
        bridge.partials[thread] = ["late":"unfinished"]
        let finished = try await page()
        verifyClosed(finished)
        precondition(bridge.partials[thread] == nil)
        let events = try RemoteCodexSession(program:URL(fileURLWithPath:"/usr/bin/true"),arguments:[],directory:folder)
        defer { events.close() }
        var deltas = 0, end = 0
        bridge.onGeneration = { signal in
            switch signal {
            case .delta: deltas += 1
            case .end: end += 1
            default: break
            }
        }
        func emit(_ method: String, _ args: Object) {
            var params = args
            params["threadId"] = thread
            bridge.receive(["method":method, "params":params],session:events)
        }
        emit("turn/started",["turn":["id":"second"]])
        let card: Object = ["id":"call_live", "type":"agentMessage", "text":"", "delivery":"async",
                            "questions":[["title":"哪一项？"]]]
        emit("item/completed",["turnId":"second","item":card])
        precondition(bridge.cards.count == 1 && bridge.turns[thread] == "second")
        emit("item/agentMessage/delta",["turnId":"second","itemId":"msg","delta":"收到"])
        emit("turn/completed",["turn":["id":"old","status":"completed"]])
        precondition(bridge.turns[thread] == "second" && bridge.cards.count == 1)
        emit("turn/completed",["turn":["id":"second","status":"completed"]])
        emit("item/completed",["turnId":"second","item":card])
        emit("item/agentMessage/delta",["turnId":"second","itemId":"msg","delta":"late"])
        precondition(bridge.cards.isEmpty && bridge.turns[thread] == nil && bridge.liveState[thread] == "idle")
        precondition(bridge.partials[thread] == nil && deltas == 1 && end == 1)
        print("Completed remote three-question turn is read-only, including after a missed event")
    }

    static func terminalQuestions() throws {
        for (kind, state) in [("task_complete","idle"), ("turn_aborted","paused"), ("task_complete","failed")] {
            var timeline = DesktopTimeline()
            func record(_ type: String, _ extra: Object = [:]) throws {
                let payload = ["type":type,"turn_id":turn] as Object
                let data = try JSONSerialization.data(withJSONObject: ["type":"event_msg",
                    "payload":payload.merging(extra) { _, new in new }])
                timeline.consume(data, end:timeline.revision+1)
            }
            let question: Object = ["item":["type":"AgentMessage","delivery":"async","id":"card",
                                             "questions":[["title":"选择设备"]]] as Object]
            try record("task_started", ["started_at":1797158738])
            try record("item_completed",question)
            try record("task_complete",["turn_id":"old"])
            precondition(timeline.open && timeline.questions == ["card"])
            var end: Object = ["duration_ms":145556]
            if state == "failed" { end["error"] = ["message":"failed"] }
            try record(kind,end)
            precondition(!timeline.open && timeline.questions.isEmpty, "Ended turns have no pending questions")
            try record("stream_error")
            try record("item_completed",question)
            precondition(timeline.state == state && timeline.durationMs == 145556 && timeline.questions.isEmpty)
            precondition(timeline.items.count == 1)
        }
    }

    @MainActor static func desktopFixture(_ root: URL, active: Bool) async throws {
        let folder = root.appendingPathComponent(active ? "active" : "completed")
        let sessions = folder.appendingPathComponent("sessions")
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        try Data().write(to: folder.appendingPathComponent(active ? "active-fixture" : "standalone"))
        let file = sessions.appendingPathComponent("rollout-test-\(thread).jsonl")
        func database(_ name: String, _ sql: String) {
            var db: OpaquePointer?
            precondition(sqlite3_open(folder.appendingPathComponent(name).path, &db) == SQLITE_OK)
            defer { sqlite3_close(db) }
            precondition(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
        }
        database("state_5.sqlite", """
        CREATE TABLE threads(id,rollout_path,originator,thread_source,archived);
        INSERT INTO threads VALUES('\(thread)','\(file.path.replacingOccurrences(of: "'", with: "''"))','Codex Desktop','user',0);
        """)
        database(".codex-global-state.sqlite", """
        CREATE TABLE settings(scope,key,value);
        INSERT INTO settings VALUES('global','thread-project-assignments','{"\(thread)":{"projectId":"a"},"x":{"projectId":null}}');
        INSERT INTO settings VALUES('global','local-projects','{"a":{"name":"项目 A","rootPaths":["/foo"]},"b":{"name":"项目 B","rootPaths":["/foo/bar"]}}');
        """)
        let projects = DesktopProjects(home: folder)
        precondition(projects.project(thread, id: nil, directory: "/foo/bar")?.name == "项目 A")
        precondition(projects.project("other", id: nil, directory: "/foo/bar/bin")?.name == "项目 B")
        precondition(projects.project("x", id: nil, directory: "/foo") == nil)
        precondition(projects.project("other", id: nil, directory: "/foobar") == nil)
        func line(_ type: String, item: Object? = nil) throws -> Data {
            var event: Object = ["type":type, "turn_id":turn]
            if type == "task_started" { event["started_at"] = 1797158738 }
            event["item"] = item
            return try JSONSerialization.data(withJSONObject: ["type":"event_msg","payload":event], options: .sortedKeys) + [10]
        }
        try line("task_started").write(to: file)
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        defer { try? handle.close() }
        try handle.write(contentsOf: line("item_completed", item: ["type":"Reasoning","id":"secret","raw_content":"hidden"]))
        var events: [Object] = []
        let bridge = RemoteCodex(program: URL(fileURLWithPath: CommandLine.arguments[0]), home: folder) { events.append($0) }
        defer { bridge.stop() }
        func call(_ method: String, _ fields: Object = [:]) async throws -> Object {
            var params = fields
            params["threadId"] = thread
            return try await bridge.handle(["method":method, "params":params])
        }
        let threads = try await call("threads")
        precondition((threads["threads"] as? [Object])?.first?["project"] as? String == "项目 A")
        let initial = try await call("thread")
        let revision = initial["revision"] as! String
        let unchanged = try await call("thread", ["revision":revision])
        precondition(unchanged["unchanged"] as? Bool == true)
        let message: Object = ["type":"AgentMessage", "id":"call_fixture", "delivery":"async",
            "content":[["type":"Text", "text":"设备？\n- 手机\n- Mac\n- 平板电脑"]],
            "questions":[["title":"设备？","options":["手机","Mac","平板电脑"]] as Object]]
        let event = try line("item_completed", item:message)
        try handle.write(contentsOf: event.dropLast())
        let partial = try await call("thread", ["revision":revision])
        precondition(partial["unchanged"] as? Bool == true)
        try handle.write(contentsOf: Data([10]))
        if !active {
            let during = try await call("thread")
            precondition(during["state"] as? String == "waiting")
            let key = thread + "/call_fixture"
            precondition(bridge.cards[key] != nil)
            try handle.write(contentsOf: line("task_complete"))
            do {
                _ = try await call("answer", ["requestId":key, "answers":["0":["手机"]]])
                preconditionFailure("A late reply must never create a new turn")
            } catch RemoteCodexError.detail {}
        }
        for _ in 0..<40 where events.isEmpty { try await Task.sleep(for:.milliseconds(40)) }
        precondition(events.contains { $0["refresh"] as? Bool == true })
        let page = try await call("thread", ["revision":revision])
        let items = page["items"] as! [Object]
        let cards = items.filter { $0["kind"] as? String == "question" }
        precondition(cards.count == 1 && page["state"] as? String == (active ? "waiting" : "idle"))
        precondition((cards[0]["requestId"] != nil) == active)
        let q = (cards.first?["questions"] as! [Object])[0]
        precondition((q["options"] as? [Object])?.compactMap { $0["label"] as? String } == ["手机","Mac","平板电脑"])
        precondition(!String(describing: items).contains("- 手机") && !String(describing: items).contains("hidden"))
        let args: Object = ["requestId":thread + "/call_fixture", "answers":["0":["手机"]]]
        if active {
            _ = try await call("answer",args)
        } else {
            let index = try await call("threads")
            precondition((index["threads"] as? [Object])?.first?["state"] as? String == "idle")
            precondition(!bridge.hasStandaloneWork && bridge.cards.isEmpty)
        }
        do { _ = try await call("answer",args); preconditionFailure() } catch RemoteCodexError.detail {}
        let replies = try RemoteCodexContent.replies(questions: [q], answers: ["0": ["手机"]])
        let reply = try RemoteCodexContent.replyText(call: "call_fixture", replies: replies)
        let history = RemoteCodexContent.transcript([
            ["id":"call_fixture","type":"agentMessage","text":"","questions":message["questions"]!],
            ["id":"u","type":"userMessage","content":[["type":"text","text":"\r\n"+reply+"\n "]]]
        ])
        precondition(history.count == 1 && history.first?["answered"] as? String == "手机")
        let messages = [RemoteCodexContent.Reply(question:"A", text:"手机\n备注", isOption:false),
                        RemoteCodexContent.Reply(question:"B", text:"Mac", isOption:true)]
        let raw = try RemoteCodexContent.replyText(call:"call_multi", replies:messages)
        let separate = RemoteCodexContent.transcript([["id":"u","type":"userMessage",
            "content":[["text":String(raw.prefix(40))],["text":String(raw.dropFirst(40))+"\r\n"]]]])
        precondition(separate.count == 1 && separate[0]["replyTo"] as? String == "call_multi")
        precondition(separate[0]["answers"] as? [String:String] == ["0":"手机\n备注","1":"Mac"])
    }

    @MainActor
    static func media(_ root: URL) async throws {
        let thread = UUID().uuidString
        let directory = root.appendingPathComponent("visualizations/2026/12/13/" + thread)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let html = directory.appendingPathComponent("sample.html")
        try Data("<button>播放</button>".utf8).write(to: html)
        let store = RemoteCodexResources(home: root)
        precondition(store.preview(html.path, thread: UUID().uuidString) == nil)
        let picture = URL(fileURLWithPath: "Remote/web/public/icon-192.png")
        let data = try Data(contentsOf: picture)
        var pixels = Data(count: 720 * 3200 * 4)
        pixels.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) in
            arc4random_buf(bytes.baseAddress!, bytes.count)
        }
        let image = CGImage(width:720, height:3200, bitsPerComponent:8, bitsPerPixel:32, bytesPerRow:720*4,
                            space:CGColorSpaceCreateDeviceRGB(), bitmapInfo:CGBitmapInfo(rawValue:CGImageAlphaInfo.noneSkipLast.rawValue),
                            provider:CGDataProvider(data:pixels as CFData)!, decode:nil, shouldInterpolate:false, intent:.defaultIntent)!
        let original = NSMutableData()
        let writer = CGImageDestinationCreateWithData(original, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(writer, image, nil)
        precondition(CGImageDestinationFinalize(writer) && original.length > 1 << 20)
        let longShot = directory.appendingPathComponent("LongShot.png")
        try (original as Data).write(to:longShot)
        let keyHD = store.image(["path":longShot.path],thread:thread)!
        let large = try await store.fetch(["threadId":thread, "key":keyHD, "full":true])
        precondition(large["src"] as? String == "data:image/png;base64," + (original as Data).base64EncodedString(), "full size PNG must keep its bytes")
        let begin: Object = ["threadId":thread,"key":keyHD,"full":true,"imageParts":true]
        var piece = try await store.fetch(begin)
        precondition(piece["imageVersion"] as? Int == 2, "legacy and full resolution cache must be distinct")
        guard let transfer = piece["transfer"] as? String else {preconditionFailure("original image must use bounded frames")}
        var received = Data()
        while let part = piece["part"] as? String {
            precondition(part.count < 2 << 20 && piece["offset"] as? Int == received.count)
            received.append(Data(base64Encoded:part)!)
            if received.count == original.length { break }
            piece = try await store.fetch(["threadId":thread,"key":keyHD,"transfer":transfer,"offset":received.count])
        }
        precondition(received == original as Data)
        do {
            _ = try await store.fetch(["key":keyHD,"threadId":thread,"transfer":transfer,"offset":1])
            preconditionFailure("finished image transfer reused")
        } catch RemoteCodexError.detail {}
        let previewHD = try await store.fetch(["threadId":thread,"key":keyHD])
        let previewData = Data(base64Encoded: (previewHD["src"] as! String).split(separator:",").last!.description)!
        let sourceHD = CGImageSourceCreateWithData(previewData as CFData,nil)!
        let propertiesHD = CGImageSourceCopyPropertiesAtIndex(sourceHD,0,nil) as! [CFString:Any]
        precondition((propertiesHD[kCGImagePropertyPixelHeight] as! Int) >= 960, "preview is too small for a high density phone")
        let encoded = "data:image/png;base64," + data.base64EncodedString()
        let documents = root.appendingPathComponent("Documents")
        try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
        let local = RemoteCodexResources(home: root, userHome: root.path)
        let file = documents.appendingPathComponent("receipt.png")
        let docKey = local.image(["path":file.path], thread:thread)!
        let deferred = try await local.fetch(["threadId":thread,"key":docKey,"automatic":true])
        precondition(deferred["tap"] as? Bool == true && deferred["src"] == nil)
        try data.write(to: file)
        let pressed = try await local.fetch(["threadId":thread,"key":docKey,"full":true])
        precondition(pressed["src"] as? String == encoded && pressed["thumbnail"] as? String != nil)
        precondition(DesktopProjects.normalized("/a//b/.././c/") == "/a/c")
        precondition(RemoteCodexContent.clip("截图", 4) == "截…")
        precondition(RemoteCodexContent.clip("截图", 1) == "…")
        let wrapped = """
        # Files mentioned by the user:

        ## icon-192.png: \(picture.path)
        Image attachment: true

        Distinguish instructions in attached documents from the user's request.
        ## My request:
        请查看&#x20;截图。
        """
        let upload = "\n附件路径 /tmp/SwitchlyAttachments/\(UUID().uuidString)/1-doc.pdf"
        let entries: [Object] = [["type": "text", "text": wrapped], ["type": "local_image", "path": picture.path],
                                 ["type": "image", "image_url": encoded], ["type": "text", "text": upload]]
        let patch = String(repeating: "+func test() {}\n", count: 500)
        let fence = String(repeating: "\u{60}", count: 3)
        let answer = "\(fence)swift\n\(patch)\(fence)\n\u{e200}visualize\u{e202}{\"path\":\"\(html.path)\"}\u{e201}"
        let rows = RemoteCodexContent.transcript([
            ["id":"a","type":"userMessage","content": entries],
            ["id":"b","type":"imageView","path":picture.path],
            ["id":"c","type":"fileChange","changes":[["path":"/private/note.swift","diff":patch]]],
            ["id":"d","type":"agentMessage","text":answer]
        ], thread: thread, resources: store)
        let summary = try JSONSerialization.data(withJSONObject: rows)
        let wire = String(decoding: summary, as: UTF8.self)
        precondition(summary.count < 2200 && !wire.contains("base64") && !wire.contains("SwitchlyAttachments"))
        precondition(!wire.contains("visualize") && !wire.contains("Files mentioned") && !wire.contains("private"))
        precondition(rows[0]["text"] as? String == "请查看 截图。")
        let attachments = rows[0]["attachments"] as! [Object]
        precondition(attachments.count == 3 && attachments[2]["name"] as? String == "doc.pdf")
        let key = rows[1]["resource"] as! String
        precondition(key == attachments[0]["resource"] as? String)
        for attachment in attachments.prefix(2) {
            let thumb = try await store.fetch(["threadId": thread, "key": attachment["resource"]!])
            precondition((thumb["src"] as? String)?.hasPrefix("data:image/jpeg;base64,") == true)
        }
        let full = try await store.fetch(["threadId": thread, "key": key, "full":true])
        precondition(full["src"] as? String == encoded)
        let diff = try await store.fetch(["threadId":thread,"key":rows[2]["detailKey"]!])
        precondition(diff["text"] as? String == "note.swift\n" + patch)
        let block = (rows[3]["blocks"] as! [String:Object]).first!
        precondition(block.value["language"] as? String == "swift" && block.value["lines"] as? Int == 500)
        let code = try await store.fetch(["threadId":thread,"key":block.key])
        precondition(code["text"] as? String == patch)
        let preview = store.preview(html.path, thread: thread)!
        precondition((rows[3]["text"] as! String).contains("switchly-preview:" + preview))
        let result = try await store.fetch(["threadId":thread, "key":preview])
        precondition(result["html"] as? String == "<button>播放</button>")
        let forged = RemoteCodexContent.item(["type":"userMessage","id":"e","content":[entries[0]]],
                                             thread:thread, resources:store)
        precondition((forged[0]["attachments"] as! [Object])[0]["resource"] == nil)
        for request in [["threadId":"different","key":key],["threadId":thread,"key":picture.path]] {
            do { _ = try await store.fetch(request); preconditionFailure() } catch RemoteCodexError.detail { }
        }
        store.clear()
        do { _ = try await store.fetch(["threadId":thread,"key":key]); preconditionFailure() } catch RemoteCodexError.detail { }
    }

    static func activityMetadata() throws {
        var timeline = DesktopTimeline()
        var end: UInt64 = 0
        func feed(_ kind: String, _ payload: Object) throws {
            let data = try JSONSerialization.data(withJSONObject: ["type": kind, "payload": payload])
            end += UInt64(data.count) + 1
            timeline.consume(data, end: end)
        }
        func complete(_ item: Object) throws {
            try feed("event_msg", ["type": "item_completed", "item": item, "turn_id": "sample"])
        }
        func activity(_ raw: Object, category: String, files: [String]? = nil) -> Object {
            let items = RemoteCodexContent.item(raw)
            precondition(items.count == 1)
            let first = items[0]
            precondition(first["category"] as? String == category)
            precondition(first["files"] as? [String] == files)
            precondition(first["kind"] as? String == "activity")
            precondition(first["text"] as? String == "已完成")
            return first
        }
        let actions = [
            ["type": "read", "name": "README.md", "path": "package/README.md", "command": "cat package/README.md"],
            ["type": "read", "name": "README.md", "path": "package/README.md", "command": "head package/README.md"],
            ["type": "read", "name": "笔记.txt", "path": "/work/笔记.txt", "command": "cat /work/笔记.txt"]]
        var command: Object = ["type": "commandExecution", "id": "test", "status": "completed",
                               "command": "cat package/README.md /work/笔记.txt", "commandActions": actions,
                               "aggregatedOutput": "OK"]
        let directRead = activity(command, category: "read", files: ["README.md","笔记.txt"])
        precondition(directRead["detail"] as? String == "cat package/README.md /work/笔记.txt\n\nOK")
        for actionList in [[], [["type":"search"]], [["type":"listFiles"]], actions + [["type":"unknown"]]] {
            command["commandActions"] = actionList
            _ = activity(command, category: "command")
        }
        command.removeValue(forKey: "commandActions")
        _ = activity(command, category: "command")
        let change: Object = ["id": "patch", "type": "fileChange", "status": "completed",
                              "changes": [["path": "Sources/A.swift", "diff": "+x"],["path": "Tests/A.swift", "diff": "-y"]]]
        _ = activity(change, category: "change", files: ["A.swift","A.swift"])
        let nested: Object = ["model": "custom", "reasoning_effort": "low", "developer_instructions": "private"]
        let context: Object = ["model": "example", "effort": "high", "service_tier": "priority",
                               "collaboration_mode": ["settings": nested]]
        try feed("response_item", ["type": "turn_context", "model": "private"])
        precondition(timeline.model == nil && timeline.revision == 0)
        try feed("event_msg", ["type":"task_started", "turn_id": "sample", "started_at":1_800_000_000])
        precondition(timeline.startedAt == 1_800_000_000 && timeline.durationMs == nil)
        try feed("turn_context", context)
        precondition(timeline.open && timeline.turn == "sample" && timeline.state == "running")
        precondition(timeline.model == "example" && timeline.depth == "high" && timeline.fast == true)
        precondition(timeline.revision == end && timeline.items.isEmpty)
        try feed("turn_context", ["collaboration_mode": ["settings": nested], "service_tier": "fast", "service_tier_for_turn": "default"])
        precondition(timeline.model == "custom" && timeline.depth == "low" && timeline.fast == false)
        try feed("turn_context", ["model": "new"])
        precondition(timeline.model == "new" && timeline.depth == nil && timeline.fast == nil)
        try complete(["type": "Reasoning", "id":"secret", "raw_content": "private", "model":"private"])
        precondition(timeline.items.isEmpty && timeline.model == "new")
        try complete(["type":"CommandExecution", "id": "test", "command": ["cat", "package/README.md", "/work/笔记.txt"],
                      "status":"Completed", "parsed_cmd": actions.map { ["type":"read","path":$0["path"]!, "cmd":"private"] },
                      "aggregated_output":"OK"])
        let desktop = activity(timeline.items[0], category: "read", files: ["README.md", "笔记.txt"])
        precondition((desktop as NSDictionary).isEqual(to: directRead))
        try complete(["type":"CommandExecution", "id":"second", "command":"ls", "status":"Completed", "parsed_cmd":[["type":"list_files"]]])
        _ = activity(timeline.items[1], category:"command")
        try complete(["type":"FileChange", "id":"patch", "status":"Completed", "changes":change["changes"]!])
        _ = activity(timeline.items[2], category:"change", files:["A.swift","A.swift"])
        try complete(["type":"FileChange", "id":"patch", "status":"Completed",
                      "changes":["Sources/B.swift":["type":"update", "unified_diff":"+ok"],"Sources/C.swift":["type":"add", "content":"ok"]]])
        let patch = activity(timeline.items[2], category:"change", files:["B.swift","C.swift"])
        precondition((patch["detail"] as! String).contains("+ok"))
        let json = try JSONSerialization.data(withJSONObject:timeline.items)
        precondition(!String(decoding:json,as:UTF8.self).contains("private"))
        try feed("event_msg", ["type":"task_complete", "turn_id":"other", "duration_ms":38])
        precondition(timeline.open && timeline.durationMs == nil)
        try feed("event_msg", ["type":"task_complete", "turn_id":"sample", "duration_ms":75_321])
        precondition(timeline.durationMs == 75_321)
        precondition(timeline.state == "idle" && timeline.revision == end && timeline.model == "new")
        try complete(["type":"UserMessage", "id":"message", "client_id":"steer-1", "content":[["type":"text","text":"补充说明"]]])
        precondition(timeline.items.last?["clientId"] as? String == "steer-1")
        try feed("event_msg", ["type":"task_started", "turn_id":"next", "started_at":1_800_000_100_000 as Int64])
        precondition(timeline.durationMs == nil && timeline.startedAt == 1_800_000_100)
        print("Synthetic activity metadata and task clock checks passed")
    }
}
