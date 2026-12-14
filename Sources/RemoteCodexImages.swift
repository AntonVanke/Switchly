import Foundation

// A desktop UserMessage may reference a disposable screenshot. The immediately
// preceding user response item contains the bytes that were actually submitted.
actor DesktopImageArchive {
    private typealias Object = [String: Any]
    private struct Location {
        let range: Range<UInt64>
        let count: Int
        var outputIndex: Int?
        var generated = false
    }
    private struct Index {
        var inode: ino_t
        var offset: UInt64 = 0
        var partial = false
        var previous: Range<UInt64>?
        var viewed = [String]()
        var images: [String: Location] = [:]
    }
    private let home: URL
    private var indexes: [String: Index] = [:]
    private let maxLine = 32 << 20
    init(home: URL) { self.home = home }

    func read(thread: String, message: String, position: Int) -> Data? {
        read(thread: thread, key: "user:" + message, position: position)
    }

    func displayed(thread: String, item: String) -> Data? {
        read(thread: thread, key: "display:" + item, position: 0)
    }

    private func read(thread: String, key message: String, position: Int) -> Data? {
        guard let file = DesktopIndex(home: home).file(thread) else { return nil }
        let fd = open(file.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size > 0 else { return nil }
        var index = indexes.removeValue(forKey: thread) ?? Index(inode: info.st_ino)
        let end = UInt64(info.st_size)
        if index.inode != info.st_ino || index.offset > end { index = Index(inode: info.st_ino) }
        // A long conversation can contain hundreds of MB of earlier media.
        // Start with the newest records, then build a full index only for a miss.
        do {
            let window: UInt64 = 6 << 20
            if index.offset == 0, end > window {
                index.offset = end - window
                index.partial = true
            }
            if index.images[message] == nil && index.offset < end {
                try scan(handle, to:end, index:&index)
            }
            if index.images[message] == nil && index.partial {
                index = Index(inode:info.st_ino)
                try scan(handle, to:end, index:&index)
            }
        } catch { return nil }
        if indexes.count >= 8 { indexes.removeValue(forKey: indexes.keys.first!) }
        indexes[thread] = index
        guard let ref = index.images[message], position >= 0, position < ref.count, ref.range.count <= maxLine,
              (try? handle.seek(toOffset: ref.range.lowerBound)) != nil,
              let bytes = try? handle.read(upToCount: ref.range.count),
              let record = try? JSONSerialization.jsonObject(with: bytes) as? Object,
              let payload = record["payload"] as? Object else { return nil }
        if ref.generated {
            guard let item = payload["item"] as? Object, let id = item["id"] as? String,
                  "display:" + id == message, let result = item["result"] as? String else { return nil }
            return Data(base64Encoded: result.hasPrefix("data:image/") ? String(result.drop(while: { $0 != "," }).dropFirst()) : result)
        }
        guard record["type"] as? String == "response_item" else { return nil }
        let content: [Object]
        if ref.outputIndex != nil {
            guard payload["type"] as? String == "custom_tool_call_output",
                  let output = payload["output"] as? [Object] else { return nil }
            content = output
        } else {
            guard payload["type"] as? String == "message", payload["role"] as? String == "user",
                  let parts = payload["content"] as? [Object] else { return nil }
            content = parts
        }
        let images = content.filter { $0["type"] as? String == "input_image" }
        guard images.count == ref.count, let uri = images[ref.outputIndex ?? position]["image_url"] as? String,
              uri.hasPrefix("data:image/"), let comma = uri.firstIndex(of: ","),
              uri[..<comma].hasSuffix(";base64") else { return nil }
        return Data(base64Encoded: String(uri[uri.index(after: comma)...]))
    }

    private func record(_ line: Data, range: Range<UInt64>, index: inout Index) {
        let head = String(decoding: line.prefix(768) + line.suffix(768), as: UTF8.self)
        if index.viewed.isEmpty && !["UserMessage", "ImageView", "ImageGeneration", "image_gen.generation"].contains(where: head.contains) { return }
        guard let entry = try? JSONSerialization.jsonObject(with: line) as? Object,
              let event = entry["payload"] as? Object else { index.viewed.removeAll(); return }
        if entry["type"] as? String == "token_usage_record" { return }
        if entry["type"] as? String == "event_msg", event["type"] as? String == "item_completed",
           let item = event["item"] as? Object, let id = item["id"] as? String {
            let kind = item["type"] as? String
            if kind == "ImageView" {
                index.viewed.append(id)
                return
            }
            if kind == "CommandExecution" { return }
            if kind == "UserMessage", let previous = index.previous, let content = item["content"] as? [Object] {
                let n = content.filter { ["image","local_image","localImage","input_image"].contains($0["type"] as? String ?? "") }.count
                if n > 0 { index.images["user:" + id] = Location(range: previous, count: n) }
            } else if kind == "ImageGeneration" || (kind == "Extension" && item["kind"] as? String == "image_gen.generation") {
                index.images["display:" + id] = Location(range: range, count: 1, generated: true)
            }
        }
        defer { index.viewed.removeAll() }
        guard !index.viewed.isEmpty, entry["type"] as? String == "response_item",
              event["type"] as? String == "custom_tool_call_output", let parts = event["output"] as? [Object],
              parts.filter({ $0["type"] as? String == "input_image" }).count == index.viewed.count else { return }
        for (position, id) in index.viewed.enumerated() {
            index.images["display:" + id] = Location(range: range, count: index.viewed.count, outputIndex: position)
        }
    }

    private func scan(_ handle: FileHandle, to end: UInt64, index: inout Index) throws {
        try handle.seek(toOffset: index.offset)
        var base = index.offset
        var line = Data()
        var skipFirst = index.partial && index.previous == nil

        while base < end {
            try Task.checkCancellation()
            guard let chunk = try handle.read(upToCount: min(1 << 20, Int(end - base))), !chunk.isEmpty else { break }
            var from = chunk.startIndex
            while let stop = chunk[from...].firstIndex(of: 10) {
                let next = base + UInt64(stop)
                if skipFirst {
                    // Never pair an attachment with bytes from a truncated first line.
                    skipFirst = false
                } else if next - index.offset <= maxLine {
                    line.append(chunk[from..<stop])
                    record(line, range: index.offset..<next, index: &index)
                    index.previous = index.offset..<next
                } else {
                    index.viewed.removeAll()
                    index.previous = nil
                }
                index.offset = next + 1
                line.removeAll(keepingCapacity: false)
                from = stop + 1
            }
            base += UInt64(chunk.count)
            if base - index.offset <= maxLine { line.append(chunk[from...]) }
        }
    }
}
