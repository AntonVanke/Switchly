import Foundation

enum RemoteCodexError: LocalizedError {
    case disconnected, timeout, rpc(Int), detail(String)

    var errorDescription: String? {
        switch self {
        case .disconnected: "Mac 上的 Codex 服务已断开"
        case .timeout: "Codex 响应超时，请刷新对话后确认结果"
        case .rpc(let code): "Codex 未接受此操作（\(code)）"
        case .detail(let message): message
        }
    }
}

// JSONSerialization creates an immutable, detached tree. Only the main actor consumes it.
private struct CodexPacket: @unchecked Sendable {
    let body: [String: Any]

    init?(_ bytes: Data) {
        guard let value = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any] else { return nil }
        body = value
    }
}

@MainActor
final class RemoteCodexSession {
    typealias Object = [String: Any]
    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private let writer = DispatchQueue(label: "Switchly.Codex.writer", qos: .userInitiated)
    private var nextID = 0
    private var pending: [Int: CheckedContinuation<CodexPacket, Error>] = [:]
    private var timers: [Int: Task<Void, Never>] = [:]
    private var stopped = false
    var onMessage: (Object) -> Void = { _ in }
    var onDisconnect: () -> Void = {}

    var connected: Bool { !stopped && process.isRunning }

    init(program: URL, arguments: [String], directory: URL) throws {
        process.executableURL = program
        process.arguments = arguments
        process.currentDirectoryURL = directory
        let inherit: Set<String> = ["HOME", "PATH", "LANG", "LC_ALL", "TMPDIR", "USER", "LOGNAME", "SHELL",
                                    "HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY", "NO_PROXY", "SSL_CERT_FILE", "SSL_CERT_DIR"]
        var env = ProcessInfo.processInfo.environment.filter { inherit.contains($0.key.uppercased()) }
        env["CODEX_HOME"] = directory.path
        process.environment = env
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        try process.run()
        let handle = output.fileHandleForReading
        Task.detached(priority: .userInitiated) { [weak self] in
            defer { try? handle.close() }
            var bytes = Data()
            var start = 0
            var chunk = [UInt8](repeating: 0, count: 65536)
            while true {
                let count = chunk.withUnsafeMutableBytes { Darwin.read(handle.fileDescriptor, $0.baseAddress, $0.count) }
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { break }
                bytes.append(contentsOf: chunk.prefix(count))
                if bytes.count > 64 * 1024 * 1024 { break }
                while let end = bytes[start...].firstIndex(of: 10) {
                    if let packet = CodexPacket(Data(bytes[bytes.startIndex..<end])) {
                        await self?.receive(packet)
                    }
                    bytes.removeSubrange(bytes.startIndex...end)
                    start = bytes.startIndex
                }
                start = bytes.endIndex
            }
            await self?.close()
        }
    }

    func initialize(timeout: Duration) async throws {
        let capabilities: Object = [
            "experimentalApi": true, "requiredHumanApproval": true, "requestAttestation": false,
            "optOutNotificationMethods": ["item/reasoning/textDelta", "item/reasoning/summaryTextDelta",
                                          "item/reasoning/summaryPartAdded", "rawResponseItem/completed"]
        ]
        _ = try await call("initialize", [
            "clientInfo": ["name": "switchly_remote", "title": "Switchly Remote", "version": "1"],
            "capabilities": capabilities
        ], timeout: timeout)
        try send(["method": "initialized"])
    }

    func call(_ method: String, _ params: Object, timeout: Duration = .seconds(22)) async throws -> Object {
        try Task.checkCancellation()
        nextID += 1
        let id = nextID
        let packet: CodexPacket = try await withCheckedThrowingContinuation { continuation in
            do {
                try send(["id": id, "method": method, "params": params])
                pending[id] = continuation
                timers[id] = Task { [weak self] in
                    do { try await Task.sleep(for: timeout) } catch { return }
                    self?.timers[id] = nil
                    self?.pending.removeValue(forKey: id)?.resume(throwing: RemoteCodexError.timeout)
                }
            } catch { continuation.resume(throwing: error) }
        }
        if let error = packet.body["error"] as? Object {
            throw RemoteCodexError.rpc(error["code"] as? Int ?? -1)
        }
        return packet.body["result"] as? Object ?? [:]
    }

    func send(_ payload: Object, completion: (@Sendable (Result<Void, RemoteCodexError>) -> Void)? = nil) throws {
        guard connected else { throw RemoteCodexError.disconnected }
        let handle = input.fileHandleForWriting
        let bytes = try JSONSerialization.data(withJSONObject: payload, options: .withoutEscapingSlashes) + [10]
        writer.async { [weak self] in
            do {
                try handle.write(contentsOf: bytes)
                completion?(.success(()))
            } catch {
                completion?(.failure(.disconnected))
                Task { @MainActor in self?.close() }
            }
        }
    }

    func reply(id: Any, result: Object) async throws {
        try await withCheckedThrowingContinuation { continuation in
            do {
                try send(["id": id, "result": result]) { outcome in continuation.resume(with: outcome) }
            } catch { continuation.resume(throwing: error) }
        }
    }

    private func receive(_ packet: CodexPacket) {
        if stopped { return }
        if packet.body["method"] != nil {
            onMessage(packet.body)
        } else if let id = packet.body["id"] as? Int {
            timers.removeValue(forKey: id)?.cancel()
            pending.removeValue(forKey: id)?.resume(returning: packet)
        }
    }

    func close() {
        guard !stopped else { return }
        stopped = true
        let handle = input.fileHandleForWriting
        writer.async { try? handle.close() }
        if process.isRunning { process.terminate() }
        for timer in timers.values { timer.cancel() }
        timers.removeAll()
        for call in pending.values { call.resume(throwing: RemoteCodexError.disconnected) }
        pending.removeAll()
        onDisconnect()
    }
}
