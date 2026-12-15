import Foundation
import CryptoKit

enum RemoteFailure: LocalizedError {
    case invalid, message(String)
    var errorDescription: String? {
        switch self {
        case .invalid: "手机配对验证失败"
        case .message(let explanation): explanation
        }
    }
}

struct RemoteWire {
    private let root: SymmetricKey
    private var challenge = Data()
    private var incoming: SymmetricKey?
    private var outgoing: SymmetricKey?
    private var sent: UInt64 = 0
    private var received: UInt64 = 0
    var ready: Bool { outgoing != nil }

    init(secret: Data) throws {
        guard secret.count == 32 else { throw RemoteFailure.invalid }
        root = SymmetricKey(data: secret)
    }

    static func generate() -> Data {
        SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
    }

    private func sign(_ label: UInt8, _ body: Data = Data()) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: Data([label]) + body, using: root))
    }

    var channel: String { sign(0).map { String(format: "%02x", $0) }.joined() }

    func snapshot(_ data: Data) throws -> String {
        let box = try AES.GCM.seal(data, using: SymmetricKey(data: sign(5)),
                                   authenticating: Data(("switchly.snapshot.v1/" + channel).utf8))
        guard let combined = box.combined else { throw RemoteFailure.invalid }
        return #"{"type":"snapshot","data":"\#(combined.base64EncodedString())"}"#
    }

    mutating func start() -> Data {
        challenge = Self.generate()
        outgoing = nil
        incoming = nil
        sent = 0
        received = 0
        return Data([1]) + challenge + sign(1, challenge)
    }

    mutating func authenticate(_ response: Data) throws {
        guard !ready, challenge.count == 32, response.count == 65, response.first == 2 else {
            throw RemoteFailure.invalid
        }
        let session = challenge + response.dropFirst().prefix(32)
        guard HMAC<SHA256>.isValidAuthenticationCode(response.suffix(32), authenticating: Data([2]) + session, using: root) else {
            throw RemoteFailure.invalid
        }
        incoming = SymmetricKey(data: sign(3, session))
        outgoing = SymmetricKey(data: sign(4, session))
        challenge = Data()
    }

    // Each pairing handshake derives fresh directional keys. WebSocket preserves record order.
    private func nonce(_ sequence: UInt64) throws -> AES.GCM.Nonce {
        let data = withUnsafeBytes(of: sequence.bigEndian) { Data($0) }
        return try AES.GCM.Nonce(data: Data(repeating: 0, count: 4) + data)
    }

    mutating func seal(_ plaintext: Data) throws -> Data {
        guard let outgoing else { throw RemoteFailure.invalid }
        let box = try AES.GCM.seal(plaintext, using: outgoing, nonce: nonce(sent + 1))
        sent += 1
        return box.ciphertext + box.tag
    }

    mutating func open(_ message: Data) throws -> Data {
        guard let incoming, message.count >= 16 else { throw RemoteFailure.invalid }
        let box = try AES.GCM.SealedBox(nonce: nonce(received + 1), ciphertext: message.dropLast(16), tag: message.suffix(16))
        let plain = try AES.GCM.open(box, using: incoming)
        received += 1
        return plain
    }
}

// Accepted operations outlive individual sockets, never their pairing.
@MainActor
final class RemoteSendReceipts {
    typealias Object = [String: Any]
    private var active = [UUID: Task<Void, Never>]()
    private var completed = [UUID: Result<Object, Error>]()
    private var order = [UUID]()

    func reset() {
        active.values.forEach { $0.cancel() }
        active.removeAll()
        completed.removeAll()
        order.removeAll()
    }

    func status(_ id: UUID) throws -> Object {
        if let result = completed[id] { return try result.get() }
        return active[id] != nil ? ["pending": true] : ["unknown": true]
    }

    // Duplicate submissions still return the cached result. Only an explicit
    // status lookup may upgrade an uncertain result using new desktop evidence.
    func status(_ id: UUID, recheck: @MainActor (UUID) async -> Object?) async throws -> Object {
        let cached = try status(id)
        if cached["unconfirmed"] != nil, let token = cached["lookup"] as? UUID,
           let receipt = await recheck(token), receipt["threadId"] is String,
           try status(id)["lookup"] as? UUID == token {
            completed[id] = .success(receipt)
        }
        return try status(id)
    }

    func deliver(_ id: UUID, operation: @escaping @MainActor () async throws -> Object) async throws -> Object {
        if let result = completed[id] { return try result.get() }
        if let current = active[id] {
            await current.value
        } else {
            guard active.count < 16 else { throw RemoteFailure.message("正在发送的消息过多") }
            let task = Task { @MainActor in
                let result: Result<Object, Error>
                do {
                    try Task.checkCancellation()
                    result = .success(try await operation())
                } catch { result = .failure(error) }
                guard !Task.isCancelled else { return }
                self.active[id] = nil
                self.completed[id] = result
                self.order.append(id)
                if self.order.count > 128 { self.completed.removeValue(forKey: self.order.removeFirst()) }
            }
            active[id] = task
            await task.value
        }
        return try status(id)
    }
}

@MainActor
final class RemoteConnection {
    var status: (String) -> Void = { _ in }
    var onRelayReady: () -> Void = {}
    var onRelayRejected: (String) -> Void = { _ in }
    var onAuthenticated: () throws -> Void = {}
    var onDisconnect: () -> Void = {}
    var onRequest: @MainActor ([String: Any]) async throws -> [String: Any] = { _ in [:] }
    var onRecheck: @MainActor (UUID) async -> [String: Any]? = { _ in nil }

    private var loop: Task<Void, Never>?
    private var deadline: Task<Void, Never>?
    private var heartbeat: Task<Void, Never>?
    private var pongDeadline: Task<Void, Never>?
    private var transport: URLSession?
    private var closing = false
    private var writer: Task<Void, Never>?
    private var socket: URLSessionWebSocketTask?
    private var jobs = [String: Task<Void, Never>]()
    private let receipts = RemoteSendReceipts()
    private let answers = RemoteSendReceipts()
    private var queue = [(message: URLSessionWebSocketTask.Message, cost: Int)]()
    private let resumeID = RemoteWire.generate().map { String(format: "%02x", $0) }.joined()
    private var canCache = false
    private var snapshotLimit = 128 << 10
    private var snapshots = RemoteRecent()
    private var cacheWire: RemoteWire?
    private var flush: Task<Void, Never>?
    private var buffered = 0
    private var wire: RemoteWire?
    private var sessionID = UUID()
    private var attempts = 0
    private let frameLimit = 16 << 20

    func connect(_ url: URL, secret: Data, token: String) {
        stop()
        let transport = URLSession(configuration: .ephemeral)
        self.transport = transport
        closing = false
        loop = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                self.status("正在连接中继…")
                var request = URLRequest(url: url, timeoutInterval: 20)
                if !token.isEmpty { request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
                let task = transport.webSocketTask(with: request)
                self.socket = task
                task.maximumMessageSize = self.frameLimit
                task.resume()
                do {
                    let wire = try RemoteWire(secret: secret)
                    try await task.send(.string(#"{"role":"mac","channel":"\#(wire.channel)","snapshots":1,"resume":"\#(self.resumeID)"}"#))
                    guard self.socket === task, !Task.isCancelled else { return }
                    self.expectResponse()
                    self.monitor(task)
                    while !Task.isCancelled {
                        let message = try await task.receive()
                        guard self.socket === task, !self.closing, !Task.isCancelled else { return }
                        self.pongDeadline?.cancel()
                        self.pongDeadline = nil
                        try self.receive(message, secret: secret)
                    }
                } catch {
                    guard self.socket === task, !self.closing, !Task.isCancelled else { return }
                    if task.closeCode == .policyViolation {
                        let auth = task.closeReason == Data("authorization required".utf8)
                        self.stop()
                        self.onRelayRejected(auth ? "此中继限制接入，请导入管理员提供的配置" : "中继拒绝连接，请核对配置")
                        return
                    }
                    let duplicate = task.closeCode.rawValue == 4009
                    self.status(duplicate ? "此配对已在另一台 Mac 连接" : "中继连接中断，正在重试…")
                }
                self.socket = nil
                self.heartbeat?.cancel()
                self.pongDeadline?.cancel()
                self.pongDeadline = nil
                self.canCache = false
                self.endSession()
                task.cancel(with: .goingAway, reason: nil)
                let delay = min(10, 0.5 * Double(1 << self.attempts)) * Double.random(in: 0.8...1.2)
                self.attempts = min(5, self.attempts + 1)
                try? await Task.sleep(for: .seconds(delay))
            }
        }
    }

    private func expectResponse() {
        deadline?.cancel()
        deadline = Task { [weak socket] in
            try? await Task.sleep(for: .seconds(12))
            if !Task.isCancelled { socket?.cancel(with: .goingAway, reason: nil) }
        }
    }

    private func monitor(_ task: URLSessionWebSocketTask) {
        heartbeat = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(12))
                guard !Task.isCancelled, let self, self.socket === task else { return }
                if self.pongDeadline != nil { continue }
                let grace = self.writer == nil ? 12 : 45
                self.pongDeadline = Task {
                    try? await Task.sleep(for: .seconds(grace))
                    if !Task.isCancelled { task.cancel(with: .goingAway, reason: nil) }
                }
                task.sendPing { [weak self] error in
                    Task { @MainActor in
                        guard let self, self.socket === task else { return }
                        self.pongDeadline?.cancel()
                        self.pongDeadline = nil
                        if error != nil { task.cancel(with: .goingAway, reason: nil) }
                    }
                }
            }
        }
    }

    private func endSession() {
        let active = wire?.ready == true
        sessionID = UUID()
        wire = nil
        deadline?.cancel()
        writer?.cancel()
        writer = nil
        queue.removeAll()
        buffered = 0
        jobs.values.forEach { $0.cancel() }
        jobs.removeAll()
        if active { onDisconnect() }
    }

    func stop() {
        receipts.reset()
        answers.reset()
        loop?.cancel()
        loop = nil
        heartbeat?.cancel()
        pongDeadline?.cancel()
        pongDeadline = nil
        flush?.cancel()
        flush = nil
        cacheWire = nil
        canCache = false
        snapshots = RemoteRecent()
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
        transport?.invalidateAndCancel()
        transport = nil
        attempts = 0
        endSession()
    }

    func revoke(replyTo id: String? = nil) {
        receipts.reset()
        answers.reset()
        flush?.cancel()
        flush = nil
        if canCache { enqueue(message: .string(#"{"type":"forget"}"#), cost: 17) }
        if wire?.ready == true {
            if let id { send(["id": id, "result": [:] as [String: String]]) }
            else { send(["event": "revoked"]) }
        } else if !canCache { stop(); return }
        closing = true
        jobs.values.forEach { $0.cancel() }
        let timeout = Task {
            try? await Task.sleep(for: .seconds(1))
            if !Task.isCancelled { stop() }
        }
        Task { [writer] in
            await writer?.value
            // Let the phone decrypt the last frame before the relay reports the Mac offline.
            try? await Task.sleep(for: .milliseconds(300))
            timeout.cancel()
            stop()
        }
    }

    private func receive(_ frame: URLSessionWebSocketTask.Message, secret: Data) throws {
        switch frame {
        case .string(let text):
            guard let message = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
                  message["type"] as? String == "peer", let online = message["online"] as? Bool else {
                throw RemoteFailure.invalid
            }
            endSession()
            canCache = message["snapshots"] as? Int == 1
            snapshotLimit = max(128 << 10, min(message["snapshotLimit"] as? Int ?? 0, 2 << 20))
            attempts = 0
            onRelayReady()
            guard online else { status("离线"); return }
            status("正在验证设备…")
            wire = try RemoteWire(secret: secret)
            if let frame = wire?.start() { enqueue(frame) }
            expectResponse()
        case .data(let data):
            guard let handshake = wire?.ready else { throw RemoteFailure.invalid }
            if !handshake {
                try wire?.authenticate(data)
                deadline?.cancel()
                try onAuthenticated()
                if canCache { cacheWire = try RemoteWire(secret: secret) }
                status("在线")
                send(["event": "ready", "desktopOnly": true])
                return
            }
            guard let clear = try wire?.open(data),
                  let request = try JSONSerialization.jsonObject(with: clear) as? [String: Any],
                  let id = request["id"] as? String, UUID(uuidString: id) != nil,
                  let method = request["method"] as? String, jobs[id] == nil else { throw RemoteFailure.invalid }
            if method == "ping" { send(["id": id, "result": [:] as [String: String]]); return }
            guard jobs.count < 16 else {
                send(["id": id, "error": "请求过多，请稍后重试", "uncertain": method == "sendStatus" || method == "answerStatus"])
                return
            }
            let session = sessionID
            jobs[id] = Task { [weak self] in
                guard let self, !Task.isCancelled else { return }
                var result = ["id": id] as [String: Any]
                do {
                    let params = request["params"] as? [String: Any]
                    let client = params?["clientMessageId"] as? String
                    let answerID = params?["clientAnswerId"] as? String
                    let reply: [String: Any]
                    if method == "sendStatus" || method == "answerStatus" {
                        let cache = method == "answerStatus" ? self.answers : self.receipts
                        guard let raw = method == "answerStatus" ? answerID : client,
                              let key = UUID(uuidString: raw) else { throw RemoteFailure.invalid }
                        do { reply = try await cache.status(key, recheck: self.onRecheck) }
                        catch { reply = ["failed":error.localizedDescription] }
                    } else if method == "answer" {
                        guard let key = UUID(uuidString: answerID ?? id) else { throw RemoteFailure.invalid }
                        reply = try await self.answers.deliver(key) { try await self.onRequest(request) }
                    } else if let client, method == "send" || method == "enqueue" {
                        guard let key = UUID(uuidString: client) else { throw RemoteFailure.invalid }
                        reply = try await self.receipts.deliver(key) { try await self.onRequest(request) }
                    } else {
                        reply = try await self.onRequest(request)
                    }
                    if let reason = reply["unconfirmed"] as? String {
                        result["error"] = reason
                        result["uncertain"] = true
                    } else { result["result"] = reply }
                }
                catch { result["error"] = error.localizedDescription }
                guard !Task.isCancelled, session == self.sessionID else { return }
                self.jobs[id] = nil
                self.send(result)
                if self.canCache, let reply = result["result"] as? [String: Any],
                   self.snapshots.record(method: method, params: request["params"] as? [String: Any] ?? [:], result: reply) {
                    self.scheduleSnapshot()
                }
            }
        @unknown default: throw RemoteFailure.invalid
        }
    }

    private func scheduleSnapshot() {
        guard flush == nil else { return }
        flush = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(900)) } catch { return }
            guard let self else { return }
            self.flush = nil
            guard self.canCache, !self.closing, self.buffered < 2 << 20, let wire = self.cacheWire,
                  let raw = try? self.snapshots.encode(limit:self.snapshotLimit), let encrypted = try? wire.snapshot(raw) else { return }
            self.enqueue(message: .string(encrypted), cost: encrypted.utf8.count)
        }
    }

    func send(_ json: [String: Any]) {
        guard !closing else { return }
        if canCache, cacheWire != nil, snapshots.event(json) { scheduleSnapshot() }
        guard wire?.ready == true else { return }
        guard JSONSerialization.isValidJSONObject(json),
              let clear = try? JSONSerialization.data(withJSONObject: json),
              clear.count <= frameLimit - 16 else {
            if let id = json["id"] as? String { send(["id": id, "error": "对话内容超出单次传输限制"]) }
            return
        }
        guard let data = try? wire?.seal(clear) else {
            socket?.cancel(with: .protocolError, reason: nil)
            return
        }
        enqueue(data)
    }

    private func enqueue(_ frame: Data) {
        enqueue(message: .data(frame), cost: frame.count)
    }

    private func enqueue(message: URLSessionWebSocketTask.Message, cost: Int) {
        guard let socket else { return }
        buffered += cost
        guard buffered <= 32 << 20 else { socket.cancel(with: .messageTooBig, reason: nil); return }
        queue.append((message, cost))
        guard writer == nil else { return }
        writer = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled && !self.queue.isEmpty {
                let frame = self.queue.removeFirst()
                self.buffered -= frame.cost
                do { try await socket.send(frame.message) }
                catch {
                    if !Task.isCancelled { socket.cancel(with: .goingAway, reason: nil) }
                    return
                }
            }
            if !Task.isCancelled { self.writer = nil }
        }
    }
}
