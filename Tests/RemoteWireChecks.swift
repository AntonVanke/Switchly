import CryptoKit
import Foundation

@main
struct RemoteWireChecks {
    static func main() async throws {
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
            "order":["m1","m2","m3"],"items":[["id":"m3","kind":"assistant","text":"changed"]]
        ]))
        let data = try recent.encode()!
        let readable = String(decoding:data,as:UTF8.self)
        precondition(readable.contains("draft accepted") && readable.contains("changed") && !readable.contains("private"))
        let envelope = try mac.snapshot(data)
        let other = try mac.snapshot(data)
        precondition(envelope != other && !envelope.contains("draft accepted"))
        let duplicate = try recent.encode()
        precondition(duplicate == nil)
        print("Remote encryption, replay, snapshot filtering and integrity checks passed")
        if CommandLine.arguments.count == 2 {
            let port = Int(CommandLine.arguments[1])!
            let bridge = RemoteConnection()
            bridge.onRequest = { request in
                guard let params = request["params"] as? [String: Any] else { throw RemoteFailure.invalid }
                bridge.send(["event": "thread", "threadId": "test"])
                return params
            }
            bridge.connect(URL(string: "ws://127.0.0.1:\(port)/ws")!, secret: secret, token: "")
            try await Task.sleep(for: .seconds(35))
            bridge.stop()
        }
    }
}
