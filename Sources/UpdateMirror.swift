import Foundation
import Security

struct UpdateMirror: Sendable {
    let root: URL

    init?(host: String) {
        guard !host.isEmpty, host != "switchly.invalid",
              let address = try? RemotePairing.address(host, token: ""), address == host.lowercased(),
              let url = URL(string: "https://\(address)/updates/") else { return nil }
        root = url
    }

    func image(version: String) -> URL {
        root.appending(path: "v\(version)/Switchly.dmg")
    }

    static func preferGitHub<T: Sendable>(mirror: Self?, primary: () async throws -> T,
                                          fallback: (Self) async throws -> T) async throws -> T {
        try Task.checkCancellation()
        do { return try await primary() }
        catch {
            try Task.checkCancellation()
            guard let mirror, !(error is CancellationError), (error as? URLError)?.code != .cancelled else { throw error }
            return try await fallback(mirror)
        }
    }

    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    func latest(session: URLSession, currentVersion: String) async throws -> GitHubUpdate? {
        let url = root.appending(path: "latest.txt")
        let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
        let (bytes, response) = try await session.bytes(for: request, delegate: NoRedirect())
        guard response.url == url, (response as? HTTPURLResponse)?.statusCode == 200,
              response.expectedContentLength <= 4096,
              let cert = Bundle.main.url(forResource: "UpdateSigner", withExtension: "cer") else { throw UpdateFailure.release }
        var data = Data()
        for try await byte in bytes {
            guard data.count < 4096 else { throw UpdateFailure.release }
            data.append(byte)
        }
        return try parse(data, certificate: Data(contentsOf: cert), currentVersion: currentVersion)
    }

    func parse(_ data: Data, certificate: Data, currentVersion: String) throws -> GitHubUpdate? {
        guard data.count <= 4096, let text = String(data: data, encoding: .ascii) else { throw UpdateFailure.release }
        let lines = text.components(separatedBy: "\n")
        guard lines.count == 5, lines[4].isEmpty, let signature = Data(base64Encoded: lines[3]),
              let cert = SecCertificateCreateWithData(nil, certificate as CFData), let key = SecCertificateCopyKey(cert),
              SecKeyVerifySignature(key, .rsaSignatureMessagePKCS1v15SHA256,
                  Data((lines.prefix(3).joined(separator: "\n") + "\n").utf8) as CFData, signature as CFData, nil),
              let header = lines[0].wholeMatch(of: /Switchly 1 ([0-9.]+)/),
              let asset = lines[1].wholeMatch(of: /Switchly\.dmg ([1-9][0-9]{0,8}) ([a-f0-9]{64})/),
              let count = Int(asset.1), (1...128 * 1024 * 1024).contains(count),
              let installed = UpdateVersion(currentVersion), let version = UpdateVersion(String(header.1))
        else { throw UpdateFailure.release }
        guard version > installed else { return nil }
        return GitHubUpdate(version: String(header.1), url: GitHubUpdate.imageURL(version: String(header.1)),
                            byteCount: count, sha256: String(asset.2))
    }
}
