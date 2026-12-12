import Foundation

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
        var sent = false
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
            case "thread/read", "thread/resume": result = ["thread": t]
            case "thread/turns/list": result = ["data": [["id": "old", "status": "completed"]]]
            case "thread/items/list":
                let rows: [Object] = [
                    ["type": "agentMessage", "id": "1", "text": "示例回答", "memoryCitation": "hidden"],
                    ["type": "reasoning", "id": "2", "content": ["hidden"], "summary": ["hidden"]],
                    ["type": "userMessage", "id": "3", "content": [["type": "text", "text": "示例提问"]]]
                ]
                result = ["data": rows.map { ["item": $0] }, "nextCursor": "previous"]
            case "model/list":
                let model: Object = ["model": "sample", "displayName": "示例模型",
                                     "supportedReasoningEfforts": [["reasoningEffort": "high"]], "additionalSpeedTiers": ["fast"]]
                result = ["data": [model]]
            case "plugin/installed":
                let plugin: Object = ["id": "demo", "name": "demo", "installed": true, "enabled": true]
                result = ["marketplaces": [["plugins": [plugin]]]]
            case "app/installed": break
            case "turn/start":
                precondition(!sent && p["model"] as? String == "sample" && p["serviceTierForTurn"] as? String == "fast")
                let inputs = p["input"] as! [Object]
                precondition(inputs.count == 3 && inputs[1]["path"] as? String == "plugin://demo")
                let image = inputs[2]["url"] as? String
                precondition(image == "data:image/png;base64,dGVzdA==")
                sent = true
                result = ["turn": ["id": turn]]
            case "turn/steer":
                precondition(p["expectedTurnId"] as? String == turn)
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
        let history = try await call("thread", ["threadId": thread])
        let items = history["items"] as! [Object]
        precondition(items.count == 2 && items[0]["kind"] as? String == "user" && history["cursor"] as? String == "previous")
        precondition(!String(describing: history).contains("hidden"))
        _ = try await call("options")
        let started = try await call("send", [
            "threadId": thread, "text": "开始", "model": "sample", "depth": "high", "fast": true,
            "files": [["name": "photo.png", "data": "dGVzdA=="]], "tool": "plugin://demo"
        ])
        precondition(started["turnId"] as? String == turn)
        let answer: Object = ["threadId": thread, "requestId": try await request("question"),
                              "answers": ["choice": ["30 天"]]]
        _ = try await call("answer", answer)
        do { _ = try await call("answer", answer); preconditionFailure() } catch RemoteCodexError.detail {}
        var decision: Object = ["threadId": thread, "requestId": try await request("approval"), "decision": "acceptForSession"]
        do { _ = try await call("answer", decision); preconditionFailure() } catch RemoteCodexError.detail {}
        _ = try await call("send", ["threadId": thread, "text": "补充"])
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
        print("RemoteCodex synthetic checks passed")
    }
}
