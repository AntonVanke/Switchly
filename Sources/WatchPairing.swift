import CryptoKit
import Foundation

// The digits locate a room, never a pairing key. Commit before learning the
// watch's ephemeral point so the user can compare a single, fixed transcript.
struct WatchExchange {
    private let key = P256.KeyAgreement.PrivateKey()
    private let nonce = RemoteWire.generate()
    private let label: Data

    init(code: String) throws {
        guard code.utf8.count == 8, code.utf8.allSatisfy({ (48...57).contains($0) }) else {
            throw RemoteFailure.message("请输入手表显示的 8 位配对码")
        }
        label = Data(("switchly.watch.v1/" + code).utf8)
    }

    var channel: String { SHA256.hash(data: label).map { String(format: "%02x", $0) }.joined() }
    private var offer: Data { key.publicKey.x963Representation + nonce }
    var commitment: Data { Data([0x11]) + Data(SHA256.hash(data: offer)) }

    struct Match {
        let secret: Data
        let digits: String
        let reveal: Data
        let confirmation: Data
    }

    func match(_ frame: Data) throws -> Match {
        guard frame.count == 66, frame.first == 0x12, frame[1] == 4 else { throw RemoteFailure.invalid }
        let peer = try P256.KeyAgreement.PublicKey(x963Representation: Data(frame.dropFirst()))
        let shared = try key.sharedSecretFromKeyAgreement(with: peer)
        let info = label + key.publicKey.x963Representation + peer.x963Representation
        let root = shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: nonce, sharedInfo: info, outputByteCount: 32)
        let check = HMAC<SHA256>.authenticationCode(for: Data([0x21]), using: root)
        let value = check.prefix(4).reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        let proof = HMAC<SHA256>.authenticationCode(for: Data([0x22]), using: root)
        return Match(secret: root.withUnsafeBytes { Data($0) },
                     digits: String(format: "%06u", value % 1_000_000),
                     reveal: Data([0x13]) + offer, confirmation: Data([0x14]) + Data(proof))
    }
}

@MainActor
final class WatchPairing {
    private let session = URLSession(configuration: .ephemeral)
    private let exchange: WatchExchange
    private let socket: URLSessionWebSocketTask
    private var match: WatchExchange.Match?
    private var sending = false
    private var monitor: Task<Void, Never>?

    init(url: URL, token: String, code: String) throws {
        exchange = try WatchExchange(code: code)
        var request = URLRequest(url: url, timeoutInterval: 30)
        if !token.isEmpty { request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
        socket = session.webSocketTask(with: request)
        socket.maximumMessageSize = 1024
    }

    func request(onDrop: @escaping @MainActor () -> Void) async throws -> String {
        socket.resume()
        try await socket.send(.string(#"{"role":"mac","watchPair":1,"channel":"\#(exchange.channel)"}"#))
        guard case let .string(status) = try await socket.receive(),
              let event = try JSONSerialization.jsonObject(with: Data(status.utf8)) as? [String:Any],
              event["type"] as? String == "peer", event["online"] as? Bool == true else {
            throw RemoteFailure.message("未找到手表，请核对配对码和中继地址")
        }
        try await socket.send(.data(exchange.commitment))
        guard case let .data(frame) = try await socket.receive() else { throw RemoteFailure.invalid }
        let result = try exchange.match(frame)
        try await socket.send(.data(result.reveal))
        match = result
        monitor = Task { [weak self, socket] in
            _ = try? await socket.receive()
            if let self, !self.sending, !Task.isCancelled { onDrop() }
        }
        return result.digits
    }

    func approve(_ digits: String) async throws -> Data {
        guard let match, digits == match.digits, !sending else { throw RemoteFailure.invalid }
        sending = true
        try await socket.send(.data(match.confirmation))
        return match.secret
    }

    func cancel() {
        monitor?.cancel()
        match = nil
        socket.cancel(with: .normalClosure, reason: nil)
        session.invalidateAndCancel()
    }
}
