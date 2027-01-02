import CryptoKit
import Foundation

@main
struct RemoteWireChecks {
    @MainActor
    static func checkReceipts() async throws {
        let receipts = RemoteSendReceipts()
        let key = UUID()
        let unknown = try receipts.status(key)
        precondition(unknown["unknown"] as? Bool == true)
        var count = 0
        let request = Task { @MainActor in
            let result = try await receipts.deliver(key) {
                count += 1
                try await Task.sleep(for: .milliseconds(80))
                return ["threadId": "original"]
            }
            return result["threadId"] as? String
        }
        while count == 0 { await Task.yield() }
        request.cancel()
        let pending = try receipts.status(key)
        precondition(pending["pending"] as? Bool == true)
        let duplicate = try await receipts.deliver(key) { preconditionFailure("Should not send twice") }
        let first = try await request.value
        let stored = try receipts.status(key)
        precondition(count == 1 && first == "original" && duplicate["threadId"] as? String == first && stored["threadId"] as? String == first)
        let failure = UUID()
        _ = try? await receipts.deliver(failure) { throw RemoteFailure.message("rejected") }
        do { _ = try receipts.status(failure); preconditionFailure() }
        catch { precondition(error.localizedDescription == "rejected") }
        let delayed = UUID(), proof = UUID()
        _ = try await receipts.deliver(delayed) { ["unconfirmed":"等待核对", "lookup":proof] }
        let inconclusive = try await receipts.status(delayed) { token in
            precondition(token == proof)
            return nil
        }
        precondition(inconclusive["threadId"] == nil)
        let confirmed = try await receipts.status(delayed) { token in
            precondition(token == proof)
            return ["threadId":"original"]
        }
        precondition(confirmed["threadId"] as? String == "original")
        let duplicateDelayed = try await receipts.deliver(delayed) { preconditionFailure("Late proof cannot replay a submission") }
        precondition(duplicateDelayed["threadId"] as? String == "original")
        receipts.reset()
        let reset = try receipts.status(key)
        precondition(reset["unknown"] as? Bool == true)
    }

    static func main() async throws {
        try await checkReceipts()
        let secret = Data(0..<32)
        var mac = try RemoteWire(secret: secret)
        let root = SymmetricKey(data: secret)
        let hello = mac.start()
        let scope = hello.dropFirst().prefix(32) + RemoteWire.generate()
        func derive(_ label: UInt8) -> Data {
            Data(HMAC<SHA256>.authenticationCode(for: Data([label]) + scope, using: root))
        }
        let auth = Data([2]) + scope.suffix(32) + derive(2)
        try mac.authenticate(auth)
        precondition((try? mac.authenticate(auth)) == nil)
        let nonce = try AES.GCM.Nonce(data: Data(repeating: 0, count: 11) + Data([1]))
        let text = Data("hello".utf8)
        let box = try AES.GCM.seal(text, using: SymmetricKey(data: derive(3)), nonce: nonce)
        let frame = box.ciphertext + box.tag
        let outgoing = try mac.seal(text)
        precondition((try? mac.open(outgoing)) == nil)
        precondition((try? mac.open(frame + Data([0]))) == nil)
        let incoming = try mac.open(frame)
        precondition(incoming == text)
        precondition((try? mac.open(frame)) == nil)
        _ = mac.start()
        precondition((try? mac.authenticate(auth)) == nil)
        precondition((try? mac.open(frame)) == nil)
        var recent = RemoteRecent()
        let id = UUID().uuidString
        let records: [[String: Any]] = [
            ["id":"m1", "kind":"user","text":"draft accepted", "attachments":[["resource":"private"]]],
            ["id":"m2", "kind":"question","text":"private","requestId":"private"],
            ["id":"m3", "kind":"assistant","text":"ok","src":"private"]
        ]
        precondition(recent.record(method:"thread",params:["threadId":id],result:["items":records]))
        precondition(recent.record(method:"thread",params:["threadId":id],result:[
            "order":["m1","m2","m3"],"items":[["id":"m3","kind":"assistant","text":"changed",
                "imageNames":[id:"图.svg",UUID().uuidString:"/private/test.png","bad":"private"]]]
        ]))
        let data = try recent.encode()!
        let readable = String(decoding:data,as:UTF8.self)
        precondition(readable.contains("draft accepted") && readable.contains("changed") && !readable.contains("private"))
        precondition(readable.contains("图.svg"))
        let envelope = try mac.snapshot(data)
        let other = try mac.snapshot(data)
        precondition(envelope != other && !envelope.contains("draft accepted"))
        let duplicate = try recent.encode()
        precondition(duplicate == nil)
        precondition(!recent.record(method:"threads",params:["watch":true],result:["threads":[]]))
        precondition(!recent.record(method:"thread",params:["threadId":id,"watch":true],result:["items":[]]))
        let afterCompanion = try recent.encode()
        precondition(afterCompanion == nil)
        let activity = (0..<150).map { i -> [String:Any] in
            ["id":"activity\(i)", "kind":"activity","text":"命令", "detail":String(repeating:"a", count:1200)]
        }
        let answer: [String:Any] = ["id":"q","kind":"question","questions":[["id":"1","question":"日期？"]],
                                     "answered":"今天","answers":["1":"今天"],"requestId":"private"]
        precondition(recent.record(method:"thread", params:["threadId":id],result:["items":activity + [answer]]))
        let full = try recent.encode(limit:2 << 20)!
        let rootObject = try JSONSerialization.jsonObject(with:full) as! [String:Any]
        let pages = rootObject["pages"] as! [String:[String:Any]]
        let history = pages[id]!["items"] as! [[String:Any]]
        precondition(full.count > 128 << 10 && history.count == 151)
        precondition(history.last?["answered"] as? String == "今天" && history.last?["requestId"] == nil)
        precondition(recent.record(method:"threads", params:[:], result:["threads":[["id":id,"project":"Studio","state":"paused"]]]))
        let followUp = ["id":"follow-up","kind":"assistant","text":"new reply"]
        precondition(recent.record(method:"thread",params:["threadId":id,"prefetch":true],result:["items":[answer,followUp]]))
        let warmed = try JSONSerialization.jsonObject(with:recent.encode(limit:2 << 20)!) as! [String:Any]
        let page = (warmed["pages"] as! [String:[String:Any]])[id]!
        let merged = page["items"] as! [[String:Any]]
        precondition(merged.count == 152 && merged.last?["id"] as? String == "follow-up")
        precondition(page["state"] as? String == "paused" && page["project"] as? String == "Studio")
        precondition(recent.record(method:"thread",params:["threadId":id],result:["items":activity]))
        precondition(recent.event(["event":"thread","threadId":id,"state":"idle","durationMs":145556]))
        precondition(recent.event(["event":"thread","threadId":id,"state":"waiting","startedAt":1797159000]))
        let active = try JSONSerialization.jsonObject(with:recent.encode(limit:2 << 20)!) as! [String:Any]
        let again = (active["pages"] as! [String:[String:Any]])[id]!
        precondition(again["durationMs"] == nil && again["state"] as? String == "waiting")
        precondition(recent.event(["event":"thread","threadId":id,"state":"idle"]))
        precondition(recent.event(["event":"thread","threadId":id,"state":"idle","durationMs":1250]))
        let otherID = UUID().uuidString
        let summaries: [[String:Any]] = [["id":id,"state":"idle","durationMs":2356],
                                        ["id":otherID,"state":"waiting"]]
        precondition(recent.record(method:"threads",params:[:],result:["threads":summaries]))
        precondition(recent.event(["event":"thread","threadId":otherID,"state":"idle","durationMs":145556]))
        let compatible = try recent.encode()!
        let cache = try JSONSerialization.jsonObject(with:compatible) as! [String:Any]
        let list = cache["threads"] as! [[String:Any]]
        precondition(list.last?["state"] as? String == "idle" && list.last?["durationMs"] as? Int == 145556)
        let complete = (cache["pages"] as! [String:[String:Any]])[id]!
        precondition(complete["durationMs"] as? Int == 2356)
        let wrapped = try mac.snapshot(compatible)
        precondition(wrapped.utf8.count < 128 << 10)
        print("Remote encryption, replay, snapshot filtering and integrity checks passed")
        if CommandLine.arguments.count == 2 {
            let port = Int(CommandLine.arguments[1])!
            let bridge = RemoteConnection()
            var submissions = 0
            var answers = 0
            let delayedAnswer = UUID()
            bridge.onRecheck = { id in
                guard id == delayedAnswer else { return nil }
                return ["threadId":"test","requestId":"test/delayed","answers":answers]
            }
            bridge.onRequest = { request in
                guard let params = request["params"] as? [String: Any] else { throw RemoteFailure.invalid }
                if request["method"] as? String == "answer" {
                    guard let requestID = params["requestId"] as? String else { throw RemoteFailure.invalid }
                    answers += 1
                    if requestID == "test/expired" { throw RemoteFailure.message("expired") }
                    if requestID == "test/delayed" { return ["unconfirmed":"checking", "lookup":delayedAnswer] }
                    try await Task.sleep(for:.milliseconds(650))
                    return ["threadId":"test","requestId":requestID,"answers":answers]
                }
                if request["method"] as? String == "send" {
                    submissions += 1
                    if params["reject"] != nil { throw RemoteFailure.message("rejected") }
                    try await Task.sleep(for: .milliseconds(650))
                    return ["threadId": "test", "submissions": submissions]
                }
                bridge.send(["event": "thread", "threadId": "test"])
                return params
            }
            bridge.connect(URL(string: "ws://127.0.0.1:\(port)/ws")!, secret: secret, token: "")
            try await Task.sleep(for: .seconds(35))
            bridge.stop()
        }
    }
}
