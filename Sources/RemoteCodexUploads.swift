import Foundation

struct RemoteUpload: Sendable {
    let file: URL

    // Only Switchly staging directories add a sequence number to the name.
    static func displayName(_ file: URL) -> String {
        let directory = file.deletingLastPathComponent()
        let name = file.lastPathComponent
        guard directory.deletingLastPathComponent().lastPathComponent == "SwitchlyAttachments",
              UUID(uuidString:directory.lastPathComponent) != nil else { return name }
        return name.replacingOccurrences(of: #"^\d+-"#, with:"", options:.regularExpression)
    }

    static func isImage(_ file: URL) -> Bool {
        ["png","jpg","jpeg","webp","gif","heic","heif","tiff","bmp"].contains(file.pathExtension.lowercased())
    }

    static func filename(_ name: String) -> String {
        let leaf = (name as NSString).lastPathComponent
            .replacingOccurrences(of: #"[^\p{L}\p{N}._ -]"#, with: "_", options: .regularExpression)
        if leaf.isEmpty || leaf == "." || leaf == ".." { return "file" }
        if leaf.utf8.count < 230 { return leaf }
        let ext = String((leaf as NSString).pathExtension.prefix(12))
        return String(leaf.prefix(42)) + (ext.isEmpty ? "" : "." + ext)
    }

    var input: [String: Any] {
        if ["png","jpg","jpeg","webp","gif"].contains(file.pathExtension.lowercased()) {
            return ["type":"localImage", "path":file.path]
        }
        return ["type":"text", "text":"\n附件路径 " + file.path, "text_elements":[String]()]
    }
}

actor RemoteUploads {
    private struct Partial {
        let device: String
        let file: URL
        let size: Int
        var count = 0
        var last = ContinuousClock.now
        var delivered = false
    }
    private var items = [String: Partial]()
    private let root: URL
    private var cleaner: Task<Void,Never>?

    init(root: URL = FileManager.default.temporaryDirectory.appendingPathComponent("SwitchlyAttachments", isDirectory: true)) {
        self.root = root
    }

    private func remove(_ key: String) {
        guard let item = items.removeValue(forKey: key), !item.delivered else { return }
        try? FileManager.default.removeItem(at: item.file.deletingLastPathComponent())
    }

    private func clean() {
        for (key, item) in items where item.last.duration(to: .now) >= .seconds(3600) { remove(key) }
        if items.isEmpty { cleaner?.cancel(); cleaner = nil }
    }

    func release(_ device: String) {
        for (key, item) in items where item.device == device { remove(key) }
    }

    func begin(device: String, name: String, size: Int) throws -> String {
        guard size >= 0, !name.isEmpty else { throw RemoteCodexError.detail("附件信息不完整") }
        let folder = root.appendingPathComponent(UUID().uuidString, isDirectory:true)
        let url = folder.appendingPathComponent("1-" + RemoteUpload.filename(name), isDirectory:false)
        try FileManager.default.createDirectory(at:folder, withIntermediateDirectories:true, attributes:[.posixPermissions:0o700])
        let fd = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else {
            try? FileManager.default.removeItem(at:folder)
            throw RemoteCodexError.detail("Mac 无法保存附件")
        }
        close(fd)
        let key = UUID().uuidString
        items[key] = Partial(device:device, file:url, size:size)
        if cleaner == nil {
            cleaner = Task { [weak self] in
                while !Task.isCancelled {
                    do { try await Task.sleep(for:.seconds(300)) } catch { return }
                    guard let self else { return }
                    await self.clean()
                }
            }
        }
        return key
    }

    func offset(_ key: String, device: String) -> Int? {
        guard let item = items[key], item.device == device else { return nil }
        return item.count
    }

    func append(_ key: String, device: String, offset: Int, data: String) throws -> Int {
        guard var item = items[key], item.device == device, item.count == offset, !item.delivered,
              data.utf8.count <= 1_400_000, let bytes = Data(base64Encoded:data),
              !bytes.isEmpty, bytes.count <= item.size - item.count else {
            throw RemoteCodexError.detail("附件进度已变化，请重试")
        }
        let fd = open(item.file.path, O_WRONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { remove(key); throw RemoteCodexError.detail("附件已失效") }
        let handle = FileHandle(fileDescriptor:fd, closeOnDealloc:true)
        defer { try? handle.close() }
        do {
            try handle.seek(toOffset: UInt64(offset))
            try handle.write(contentsOf:bytes)
        } catch {
            remove(key)
            throw RemoteCodexError.detail("附件写入失败，请检查 Mac 剩余空间")
        }
        item.count += bytes.count
        item.last = .now
        items[key] = item
        return item.count
    }

    func resolve(_ keys: [String], device: String) throws -> [RemoteUpload] {
        let results = try keys.map { key -> RemoteUpload in
            guard let item = items[key], item.device == device, item.size == item.count,
                  let info = try? FileManager.default.attributesOfItem(atPath:item.file.path),
                  info[.type] as? FileAttributeType == .typeRegular, info[.size] as? Int == item.size else {
                throw RemoteCodexError.detail("附件尚未上传完成")
            }
            return RemoteUpload(file:item.file)
        }
        for key in keys { items[key]?.delivered = true }
        return results
    }
}
