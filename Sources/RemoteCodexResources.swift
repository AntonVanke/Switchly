import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Only references issued for this thread can be resolved. Requests never supply a Mac path.
final class RemoteCodexResources {
    typealias Object = [String: Any]
    private enum Source: Hashable, Sendable {
        case file(String), encoded(String), text(String), preview(URL)
        case attachment(String, Int, String?), displayed(String, String?), recovered(Data)
        var cost: Int {
            switch self {
            case .encoded(let value), .text(let value): value.utf8.count
            case .file, .preview, .attachment, .displayed: 128
            case .recovered(let data): data.count
            }
        }
    }
    private struct Entry: Hashable {
        let thread: String
        let source: Source
    }
    private var tokens: [Entry: String] = [:]
    private var entries: [String: Entry] = [:]
    private var order = [String]()
    private var bytes = 0
    private let root: URL
    private let archive: DesktopImageArchive
    private let documents: [String]

    init(home: URL, userHome: String = NSHomeDirectory()) {
        archive = DesktopImageArchive(home: home)
        root = home.appendingPathComponent("visualizations").standardizedFileURL.resolvingSymlinksInPath()
        let protected = ["/Documents/", "/Desktop/", "/Downloads/", "/Library/Mobile Documents/com~apple~CloudDocs/"]
        documents = protected.map { userHome + $0 }
    }

    func clear() {
        tokens.removeAll()
        entries.removeAll()
        order.removeAll()
        bytes = 0
    }

    private func register(_ source: Source, thread: String) -> String {
        let entry = Entry(thread: thread, source: source)
        if let token = tokens[entry] {
            if let index = order.firstIndex(of: token) { order.remove(at: index) }
            order.append(token)
            return token
        }
        let token = UUID().uuidString
        tokens[entry] = token
        entries[token] = entry
        order.append(token)
        bytes += source.cost
        while order.count > 768 || bytes > 48 * 1024 * 1024 {
            guard let removed = entries.removeValue(forKey: order.removeFirst()) else { continue }
            tokens[removed] = nil
            bytes -= removed.source.cost
        }
        return token
    }

    func image(_ item: Object, thread: String, message: String? = nil, position: Int = 0) -> String? {
        let original = item["path"] as? String
        let path = original.flatMap { value in
            if value.hasPrefix("file:///"), let url = URL(string: value), url.isFileURL { return url.path }
            return value
        }
        if let path, path.hasPrefix("/"), path.utf8.count < 4096 {
            if let message { return register(.attachment(message, position, path), thread: thread) }
            if let token = order.last(where: { token in
                guard let entry = entries[token], entry.thread == thread,
                      case .attachment(_, _, let original) = entry.source else { return false }
                return original == path
            }) { return token }
            if let id = item["id"] as? String, item["type"] as? String == "imageView" {
                return register(.displayed(id, path), thread: thread)
            }
            return register(.file(path), thread: thread)
        }
        if let id = item["id"] as? String, item["archived"] as? Bool == true || item["type"] as? String == "imageView" {
            return register(.displayed(id, nil), thread: thread)
        }
        if let uri = item["url"] as? String ?? item["image_url"] as? String ?? item["result"] as? String,
           uri.utf8.count <= 16_000_000, !uri.isEmpty {
            if uri.hasPrefix("data:image/"), let comma = uri.firstIndex(of: ","),
               uri[..<comma].hasSuffix(";base64") {
                return register(.encoded(String(uri[uri.index(after: comma)...])), thread: thread)
            }
            if item["type"] as? String == "imageGeneration", !uri.contains(":") {
                return register(.encoded(uri), thread: thread)
            }
        }
        if let message { return register(.attachment(message, position, nil), thread: thread) }
        return nil
    }

    func viewedImage(_ path: String, thread: String) -> String? {
        order.last { token in
            guard let entry = entries[token], entry.thread == thread else { return false }
            switch entry.source {
            case .file(let original): return original == path
            case .displayed(_, let original), .attachment(_, _, let original): return original == path
            default: return false
            }
        }
    }

    func detail(_ text: String, thread: String) -> String {
        register(.text(text), thread: thread)
    }

    func preview(_ path: String, thread: String) -> String? {
        guard UUID(uuidString: thread) != nil, path.hasPrefix("/"), path.utf8.count < 4096 else { return nil }
        guard path.hasSuffix(".html") else { return nil }
        let file = URL(fileURLWithPath: path, isDirectory: false).standardizedFileURL
        let directory = file.deletingLastPathComponent()
        guard file.pathExtension == "html", directory.lastPathComponent == thread,
              file.path.hasPrefix(root.path + "/"), file.resolvingSymlinksInPath().path == file.path,
              directory.pathComponents.count == root.pathComponents.count + 4 else { return nil }
        return register(.preview(file), thread: thread)
    }

    @MainActor
    func fetch(_ params: Object) async throws -> Object {
        guard let thread = params["threadId"] as? String, let token = params["key"] as? String,
              let entry = entries[token], entry.thread == thread else {
            throw RemoteCodexError.detail("请刷新对话后重试")
        }
        let full = params["full"] as? Bool == true
        let source: Source
        if case .attachment(let message, let position, let path) = entry.source {
            if let data = await archive.read(thread: thread, message: message, position: position) {
                source = .recovered(data)
            } else if let path {
                source = .file(path)
            } else {
                throw RemoteCodexError.detail("图片已不可用")
            }
        } else if case .displayed(let id, let path) = entry.source {
            if let data = await archive.displayed(thread: thread, item: id) { source = .recovered(data) }
            else if let path { source = .file(path) }
            else { throw RemoteCodexError.detail("图片已不可用") }
        } else {
            source = entry.source
        }
        if case .file(let path) = source, isDocument(path) {
            if params["automatic"] as? Bool == true { return ["tap": true] }
            let pair = try await Task.detached(priority: .userInitiated) {
                let url = URL(fileURLWithPath: path, isDirectory: false)
                let data = try Self.read(url, limit: 40 << 20, document: true)
                return (try Self.render(data, full: full), full ? try? Self.render(data, full: false) : nil)
            }.value
            guard entries[token] != nil else { throw RemoteCodexError.disconnected }
            var response: Object = ["src": pair.0]
            response["thumbnail"] = pair.1
            return response
        }
        let result = try await Task.detached(priority: full ? .userInitiated : .utility) {
            switch source {
            case .attachment, .displayed: throw RemoteCodexError.detail("图片已不可用")
            case .recovered(let data): return ("src", try Self.render(data, full: full))
            case .text(let value): return ("text", value)
            case .preview(let url):
                guard url.resolvingSymlinksInPath().path == url.path,
                      let data = try Self.read(url, limit: 1_048_576), let html = String(data: data, encoding: .utf8) else {
                    throw RemoteCodexError.detail("预览文件已不可用")
                }
                return ("html", html)
            case .file(let path): return ("src", try Self.render(Self.read(URL(fileURLWithPath: path, isDirectory: false), limit: 40 << 20), full: full))
            case .encoded(let value): return ("src", try Self.render(Data(base64Encoded: value), full: full))
            }
        }.value
        guard entries[token] != nil else { throw RemoteCodexError.disconnected }
        return [result.0: result.1]
    }

    private func isDocument(_ path: String) -> Bool {
        let location = DesktopProjects.normalized(path).lowercased()
        let normalized = location.hasPrefix("/system/volumes/data/") ? String(location.dropFirst("/system/volumes/data".count)) : location
        return documents.contains { normalized.hasPrefix($0.lowercased()) }
    }

    private static func read(_ url: URL, limit: Int, document: Bool = false) throws -> Data? {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        if fd < 0, document, errno == EPERM || errno == EACCES {
            throw RemoteCodexError.detail("在 Mac「隐私与安全性 → 文件与文件夹」允许 Switchly 访问图片所在文件夹")
        }
        guard fd >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_size > 0, info.st_size <= limit else { return nil }
        return try? handle.read(upToCount: Int(info.st_size))
    }

    private static func render(_ data: Data?, full: Bool) throws -> String {
        let unavailable = RemoteCodexError.detail("图片已不可用")
        guard let data, let source = CGImageSourceCreateWithData(data as CFData, nil),
              let raw = CGImageSourceGetType(source), let type = UTType(raw as String),
              [UTType.png, .jpeg, .gif, .webP, .heic, .heif, .tiff, .bmp].contains(type),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = properties[kCGImagePropertyPixelWidth] as? Int, let h = properties[kCGImagePropertyPixelHeight] as? Int,
              w > 0, h > 0, w <= 80_000_000 / h else { throw unavailable }
        if full, data.count <= (type == .gif ? 6 << 20 : 768 << 10), [.png, .jpeg, .gif, .webP].contains(type), let mime = type.preferredMIMEType {
            return "data:\(mime);base64," + data.base64EncodedString()
        }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                        kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceThumbnailMaxPixelSize: full ? 2400 : 384]
        let output = NSMutableData()
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              let writer = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw unavailable
        }
        CGImageDestinationAddImage(writer, image, [kCGImageDestinationLossyCompressionQuality: full ? 0.86 : 0.79] as CFDictionary)
        guard CGImageDestinationFinalize(writer) else { throw unavailable }
        return "data:image/jpeg;base64," + (output as Data).base64EncodedString()
    }
}
