import Foundation

struct RelayConfiguration: Sendable {
    static let defaultHost = "switchly.antonvanke.com"
    let host: String
    let token: String

    enum Issue: LocalizedError {
        case missing, address, token, file, permissions

        var errorDescription: String? {
            switch self {
            case .missing: "请输入中继服务器地址。"
            case .address: "请填写中继域名，可带 HTTPS 和端口，无需路径。"
            case .token: "请检查中继访问令牌，不能含空格或换行。"
            case .file: "无法读取中继配置，请选择包含 host 的 relay.json。"
            case .permissions: "relay.json 权限不正确，请设为仅本人可读写，或手动导入。"
            }
        }
    }

    static let localFile = URL.applicationSupportDirectory.appendingPathComponent("Switchly/relay.json")

    init(host: String, token: String = "") throws {
        let raw = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { throw Issue.missing }
        let address = raw.contains("://") ? raw : "https://" + raw
        guard !raw.contains("%"), !raw.hasSuffix(":"), !raw.hasSuffix(":/"),
              let url = URLComponents(string: address), url.scheme?.lowercased() == "https",
              let name = url.host?.lowercased(), (1...253).contains(name.utf8.count),
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
              url.path == "" || url.path == "/", url.port.map({ (1...65535).contains($0) }) ?? true else {
            throw Issue.address
        }
        let labels = name.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.allSatisfy({ label in
            (1...63).contains(label.utf8.count) && label.first != "-" && label.last != "-" &&
                label.utf8.allSatisfy { (48...57).contains($0) || (97...122).contains($0) || $0 == 45 }
        }) else { throw Issue.address }
        if let last = labels.last, last.first?.isNumber == true {
            guard labels.count == 4, labels.allSatisfy({ part in
                UInt8(part).map { String($0) == part } == true
            }) else { throw Issue.address }
        }
        self.host = name + (url.port.map { ":\($0)" } ?? "")
        // Previously paired Macs may still have a credential for the public endpoint.
        if name == Self.defaultHost && (url.port ?? 443) == 443 {
            self.token = ""
        } else {
            guard token.utf8.count <= 256, token.utf8.allSatisfy({ (33...126).contains($0) }) else { throw Issue.token }
            self.token = token
        }
    }

    // Only the protected local file can be loaded automatically. Imports are selected explicitly.
    static func read(_ url: URL, automatic: Bool = false) throws -> Self {
        struct File: Decodable { let host: String; let token: String? }
        guard url.isFileURL else { throw Issue.file }
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw Issue.file }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size <= 1024 else { throw Issue.file }
        if automatic && (info.st_uid != getuid() || info.st_mode & 0o077 != 0) { throw Issue.permissions }
        guard let data = try? handle.read(upToCount: 1025), data.count <= 1024,
              let file = try? JSONDecoder().decode(File.self, from: data) else { throw Issue.file }
        return try Self(host: file.host, token: file.token ?? "")
    }
}
