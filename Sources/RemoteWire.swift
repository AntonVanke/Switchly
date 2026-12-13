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

@MainActor
final class RemoteConnection {
    var status: (String) -> Void = { _ in }
    var onAuthenticated: () throws -> Void = {}
    var onDisconnect: () -> Void = {}
    var onRequest: @MainActor ([String: Any]) async throws -> [String: Any] = { _ in [:] }

    private var loop: Task<Void, Never>?
    private var deadline: Task<Void, Never>?
    private var heartbeat: Task<Void, Never>?
    private var pongDeadline: Task<Void, Never>?
    private var transport: URLSession?
    private var closing = false
    private var writer: Task<Void, Never>?
    private var socket: URLSessionWebSocketTask?
    private var jobs = [String: Task<Void, Never>]()
    private var queue = [Data]()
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
                    try await task.send(.string(#"{"role":"mac","channel":"\#(wire.channel)"}"#))
                    guard self.socket === task, !Task.isCancelled else { return }
                    self.expectResponse()
                    self.monitor(task)
                    while !Task.isCancelled {
                        let message = try await task.receive()
                        guard self.socket === task, !self.closing, !Task.isCancelled else { return }
                        try self.receive(message, secret: secret)
                    }
                } catch {
                    guard self.socket === task, !self.closing, !Task.isCancelled else { return }
                    let duplicate = task.closeCode.rawValue == 4009
                    self.status(duplicate ? "此配对已在另一台 Mac 连接" : "中继连接中断，正在重试…")
                }
                self.socket = nil
                self.heartbeat?.cancel()
                self.pongDeadline?.cancel()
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
                self.pongDeadline = Task {
                    try? await Task.sleep(for: .seconds(8))
                    if !Task.isCancelled { task.cancel(with: .goingAway, reason: nil) }
                }
                task.sendPing { [weak self] error in
                    Task { @MainActor in
                        guard let self, self.socket === task else { return }
                        self.pongDeadline?.cancel()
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
        loop?.cancel()
        loop = nil
        heartbeat?.cancel()
        pongDeadline?.cancel()
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
        transport?.invalidateAndCancel()
        transport = nil
        attempts = 0
        endSession()
    }

    func revoke(replyTo id: String? = nil) {
        guard wire?.ready == true else { stop(); return }
        if let id { send(["id": id, "result": [:] as [String: String]]) }
        else { send(["event": "revoked"]) }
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
            attempts = 0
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
                status("在线")
                send(["event": "ready"])
                return
            }
            guard let clear = try wire?.open(data),
                  let request = try JSONSerialization.jsonObject(with: clear) as? [String: Any],
                  let id = request["id"] as? String, UUID(uuidString: id) != nil,
                  let method = request["method"] as? String, jobs[id] == nil else { throw RemoteFailure.invalid }
            if method == "ping" { send(["id": id, "result": [:] as [String: String]]); return }
            guard jobs.count < 16 else { send(["id": id, "error": "请求过多，请稍后重试"]); return }
            let session = sessionID
            jobs[id] = Task { [weak self] in
                guard let self, !Task.isCancelled else { return }
                var result = ["id": id] as [String: Any]
                do { result["result"] = try await self.onRequest(request) }
                catch { result["error"] = error.localizedDescription }
                guard !Task.isCancelled, session == self.sessionID else { return }
                self.jobs[id] = nil
                self.send(result)
            }
        @unknown default: throw RemoteFailure.invalid
        }
    }

    func send(_ json: [String: Any]) {
        guard !closing, wire?.ready == true else { return }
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
        guard let socket else { return }
        buffered += frame.count
        guard buffered <= 32 << 20 else { socket.cancel(with: .messageTooBig, reason: nil); return }
        queue.append(frame)
        guard writer == nil else { return }
        writer = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled && !self.queue.isEmpty {
                let frame = self.queue.removeFirst()
                self.buffered -= frame.count
                do { try await socket.send(.data(frame)) }
                catch {
                    if !Task.isCancelled { socket.cancel(with: .goingAway, reason: nil) }
                    return
                }
            }
            if !Task.isCancelled { self.writer = nil }
        }
    }
}
