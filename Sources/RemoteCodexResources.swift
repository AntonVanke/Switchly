import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Only references issued for this thread can be resolved. Requests never supply a Mac path.
final class RemoteCodexResources {
    typealias Object = [String: Any]
    private enum Source: Hashable, Sendable {
        case file(String), reply(ReplyImage), encoded(String), text(String), preview(URL)
        case attachment(String, Int, String?), displayed(String, String?), recovered(Data)
        var cost: Int {
            switch self {
            case .encoded(let value), .text(let value): value.utf8.count
            case .file, .preview, .attachment, .displayed: 128
            case .reply(let image): image.path.utf8.count
            case .recovered(let data): data.count
            }
        }
    }
    private struct Entry: Hashable {
        let thread: String
        let source: Source
    }
    private struct Raster: Sendable {
        let mime: String
        let data: Data
        var uri: String { "data:" + mime + ";base64," + data.base64EncodedString() }
    }
    private struct Download {
        let key: String
        let image: Raster
        var offset: Int
        var touched = Date()
    }
    private var downloads = [String:Download]()
    private let partSize = 768 << 10
    private var tokens: [Entry: String] = [:]
    private var entries: [String: Entry] = [:]
    private var order = [String]()
    private var bytes = 0
    private let root: URL
    private let home: URL
    private let archive: DesktopImageArchive
    private let documents: [String]

    init(home: URL, userHome: String = NSHomeDirectory()) {
        self.home = home
        archive = DesktopImageArchive(home: home)
        root = home.appendingPathComponent("visualizations").standardizedFileURL.resolvingSymlinksInPath()
        let protected = ["/Documents/", "/Desktop/", "/Downloads/", "/Library/Mobile Documents/com~apple~CloudDocs/"]
        documents = protected.map { userHome + $0 }
    }

    func clear() {
        downloads.removeAll()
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

    func replyImage(_ raw: String, thread: String, directory: String, inline: Bool) -> String? {
        guard let path = ReplyImage.path(raw, directory:directory) else { return nil }
        // Viewed images are stored as rasters. Never substitute one for an SVG.
        if inline, !path.lowercased().hasSuffix(".svg"), let existing = order.last(where: { token in
            guard let entry = entries[token], entry.thread == thread else { return false }
            switch entry.source {
            case .file(let original): return original == path
            case .displayed(_, let original), .attachment(_, _, let original): return original == path
            default: return false
            }
        }) { return existing }
        guard let image = ReplyImage(path, directory:directory, home:home, thread:thread) else { return nil }
        return register(.reply(image),thread:thread)
    }

    func filename(_ key: String) -> String? {
        guard case .reply(let file) = entries[key]?.source else { return nil }
        return file.filename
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
        downloads = downloads.filter { $0.value.touched.timeIntervalSinceNow > -90 && entries[$0.value.key] != nil }
        if let transfer = params["transfer"] as? String {
            guard let stream = downloads[transfer], stream.key == token,
                  params["offset"] as? Int == stream.offset else { throw RemoteCodexError.detail("请重新加载图片") }
            return part(stream, transfer)
        }
        let full = params["full"] as? Bool == true
        let segmented = full && params["imageParts"] as? Bool == true
        let source: Source
        var original: String?
        if case .attachment(let message, let position, let path) = entry.source {
            if let data = await archive.read(thread: thread, message: message, position: position) {
                source = .recovered(data)
                original = path
            } else if let path {
                source = .file(path)
            } else {
                throw RemoteCodexError.detail("图片已不可用")
            }
        } else if case .displayed(let id, let path) = entry.source {
            if let data = await archive.displayed(thread: thread, item: id) {
                source = .recovered(data)
                original = path
            }
            else if let path { source = .file(path) }
            else { throw RemoteCodexError.detail("图片已不可用") }
        } else {
            source = entry.source
        }
        let document: Bool
        if case .file(let path) = source { document = isDocument(path) }
        else { document = false }
        if document, params["automatic"] as? Bool == true { return ["tap":true] }
        if case .text(let text) = source { return ["text":text] }
        if case .preview(let url) = source {
            let html = try await Task.detached(priority: .userInitiated) {
                guard url.resolvingSymlinksInPath().path == url.path,
                      let data = try Self.read(url, limit: 1_048_576), let html = String(data: data, encoding: .utf8) else {
                    throw RemoteCodexError.detail("预览文件已不可用")
                }
                return html
            }.value
            guard entries[token] != nil else { throw RemoteCodexError.disconnected }
            return ["html":html]
        }
        let candidate = full ? original.flatMap { isDocument($0) ? nil : $0 } : nil
        let reply: ReplyImage? = if case .reply(let image) = source { image } else { nil }
        let protected = reply.map { isDocument($0.path) } ?? false
        let (image, thumbnail) = try await Task.detached(priority: full ? .userInitiated : .utility) {
            let data: Data?
            switch source {
            case .recovered(let bytes):
                data = candidate.flatMap { Self.higherResolution($0, matching:bytes) } ?? bytes
            case .file(let path):
                data = try Self.read(URL(fileURLWithPath:path,isDirectory:false), limit:40 << 20, document:document)
            case .reply(let file):
                guard let bytes = try Self.read(URL(fileURLWithPath:file.path,isDirectory:false),
                    limit:file.vector ? 4 << 20 : 40 << 20, document:protected, beneathRoot:true) else {
                    throw RemoteCodexError.detail("请确认原图仍在 Mac 项目中")
                }
                if file.vector {
                    guard ReplyImage.staticSVG(bytes) else { throw RemoteCodexError.detail("无法预览此 SVG") }
                    return (Raster(mime:"image/svg+xml",data:bytes), nil as String?)
                }
                data = bytes
            case .encoded(let value): data = Data(base64Encoded:value)
            default: throw RemoteCodexError.detail("图片已不可用")
            }
            let image = try Self.render(data, full:full, segmented:segmented)
            let thumb = document && full ? try? Self.render(data, full:false).uri : nil
            return (image,thumb)
        }.value
        guard entries[token] != nil else { throw RemoteCodexError.disconnected }
        var result: Object
        if segmented, image.data.count > partSize {
            while downloads.count >= 4 || downloads.values.reduce(image.data.count, { $0 + $1.image.data.count }) > 80 << 20 {
                guard let first = downloads.min(by:{ $0.value.touched < $1.value.touched }) else { break }
                downloads[first.key] = nil
            }
            result = part(Download(key:token, image:image, offset:0), UUID().uuidString)
        } else { result = ["src":image.uri] }
        result["imageVersion"] = 2
        result["filename"] = reply?.filename
        result["thumbnail"] = thumbnail
        return result
    }

    private func part(_ stream: Download, _ id: String) -> Object {
        let start = stream.offset, data = stream.image.data
        let end = min(start + partSize, data.count)
        downloads[id] = end < data.count ? Download(key:stream.key, image:stream.image, offset:end) : nil
        return ["transfer":id, "offset":start, "total":data.count, "mime":stream.image.mime,
                "part":data[start..<end].base64EncodedString()]
    }

    private func isDocument(_ path: String) -> Bool {
        let location = DesktopProjects.normalized(path).lowercased()
        let normalized = location.hasPrefix("/system/volumes/data/") ? String(location.dropFirst("/system/volumes/data".count)) : location
        return documents.contains { normalized.hasPrefix($0.lowercased()) }
    }

    private static func read(_ url: URL, limit: Int, document: Bool = false, beneathRoot: Bool = false) throws -> Data? {
        let fd = open(url.path, O_RDONLY | (beneathRoot ? O_NOFOLLOW_ANY : O_NOFOLLOW) | O_NONBLOCK | O_CLOEXEC)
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

    // A file path can be reused after a chat was recorded. Compare visible pixels before preferring it.
    private static func higherResolution(_ path: String, matching saved: Data) -> Data? {
        let file = URL(fileURLWithPath:path,isDirectory:false).standardizedFileURL
        guard file.resolvingSymlinksInPath() == file,
              let current = try? read(file, limit:40 << 20), current != saved,
              let original = CGImageSourceCreateWithData(current as CFData, nil),
              let archive = CGImageSourceCreateWithData(saved as CFData, nil) else { return nil }

        func size(_ source: CGImageSource) -> (width: Int, height: Int)? {
            guard let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString:Any],
                  let w = info[kCGImagePropertyPixelWidth] as? Int, let h = info[kCGImagePropertyPixelHeight] as? Int,
                  w > 0, h > 0, w <= 80_000_000 / h else { return nil }
            return (max(w,h),min(w,h))
        }
        guard let full = size(original), let small = size(archive), full.width > small.width,
              abs(Double(full.height)*Double(small.width)/Double(full.width) - Double(small.height)) <= 2 else { return nil }

        func pixels(_ source: CGImageSource) -> [UInt8]? {
            let options: [CFString:Any] = [kCGImageSourceCreateThumbnailFromImageAlways:true,
                                           kCGImageSourceCreateThumbnailWithTransform:true,
                                           kCGImageSourceThumbnailMaxPixelSize:96]
            guard let image = CGImageSourceCreateThumbnailAtIndex(source,0,options as CFDictionary),
                  let buffer = CGContext(data:nil, width:32, height:32, bitsPerComponent:8, bytesPerRow:128,
                                         space:CGColorSpaceCreateDeviceRGB(), bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue),
                  let raw = buffer.data else { return nil }
            buffer.interpolationQuality = .high
            buffer.draw(image, in:CGRect(x:0, y:0, width:32, height:32))
            return Array(UnsafeBufferPointer(start:raw.assumingMemoryBound(to:UInt8.self),count:4096))
        }
        guard let a = pixels(original), let b = pixels(archive) else { return nil }
        var difference = 0
        for i in a.indices { difference += abs(Int(a[i]) - Int(b[i])) }
        return difference <= 6 * a.count ? current : nil
    }

    private static func render(_ data: Data?, full: Bool, segmented: Bool = false) throws -> Raster {
        let unavailable = RemoteCodexError.detail("图片已不可用")
        guard let data, let source = CGImageSourceCreateWithData(data as CFData, nil),
              let raw = CGImageSourceGetType(source), let type = UTType(raw as String),
              [UTType.png, .jpeg, .gif, .webP, .heic, .heif, .tiff, .bmp].contains(type),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = properties[kCGImagePropertyPixelWidth] as? Int, let h = properties[kCGImagePropertyPixelHeight] as? Int,
              w > 0, h > 0, w <= 80_000_000 / h else { throw unavailable }
        if full, segmented || data.count <= 10 << 20, [.png, .jpeg, .gif, .webP].contains(type), let mime = type.preferredMIMEType {
            return Raster(mime:mime, data:data)
        }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                        kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceThumbnailMaxPixelSize: min(max(w,h), full ? (segmented ? 8192 : 3840) : 1080)]
        let output = NSMutableData()
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              let writer = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw unavailable
        }
        CGImageDestinationAddImage(writer, image, [kCGImageDestinationLossyCompressionQuality: full ? 0.95 : 0.91] as CFDictionary)
        guard CGImageDestinationFinalize(writer) else { throw unavailable }
        guard output.length <= (segmented ? 64 : 11) << 20 else { throw unavailable }
        return Raster(mime:"image/jpeg", data:output as Data)
    }
}
