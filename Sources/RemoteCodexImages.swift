import Foundation

// A desktop UserMessage may reference a disposable screenshot. The immediately
// preceding user response item contains the bytes that were actually submitted.
actor DesktopImageArchive {
    private typealias Object = [String: Any]
    private struct Location {
        let range: Range<UInt64>
        let count: Int
    }
    private struct Index {
        var inode: ino_t
        var offset: UInt64 = 0
        var previous: Range<UInt64>?
        var images: [String: Location] = [:]
    }
    private let home: URL
    private var indexes: [String: Index] = [:]
    private let maxLine = 32 << 20
    init(home: URL) { self.home = home }

    func read(thread: String, message: String, position: Int) -> Data? {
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
        if index.images[message] == nil && index.offset < end {
            do { try scan(handle, to: end, index: &index) } catch { return nil }
        }
        if indexes.count >= 8 { indexes.removeValue(forKey: indexes.keys.first!) }
        indexes[thread] = index
        guard let ref = index.images[message], position >= 0, position < ref.count, ref.range.count <= maxLine,
              (try? handle.seek(toOffset: ref.range.lowerBound)) != nil,
              let bytes = try? handle.read(upToCount: ref.range.count),
              let record = try? JSONSerialization.jsonObject(with: bytes) as? Object,
              record["type"] as? String == "response_item",
              let payload = record["payload"] as? Object, payload["type"] as? String == "message",
              payload["role"] as? String == "user", let content = payload["content"] as? [Object] else { return nil }
        let images = content.filter { $0["type"] as? String == "input_image" }
        guard images.count == ref.count, let uri = images[position]["image_url"] as? String,
              uri.hasPrefix("data:image/"), let comma = uri.firstIndex(of: ","),
              uri[..<comma].hasSuffix(";base64") else { return nil }
        return Data(base64Encoded: String(uri[uri.index(after: comma)...]))
    }

    private func scan(_ handle: FileHandle, to end: UInt64, index: inout Index) throws {
        try handle.seek(toOffset: index.offset)
        var base = index.offset
        var line = Data()
        let marker = Data("\"UserMessage\"".utf8)
        while base < end {
            try Task.checkCancellation()
            guard let chunk = try handle.read(upToCount: min(1 << 20, Int(end - base))), !chunk.isEmpty else { break }
            var from = chunk.startIndex
            while let stop = chunk[from...].firstIndex(of: 10) {
                let next = base + UInt64(stop)
                if next - index.offset <= maxLine {
                    line.append(chunk[from..<stop])
                    if let previous = index.previous, line.range(of: marker) != nil,
                       let entry = try? JSONSerialization.jsonObject(with: line) as? Object,
                       entry["type"] as? String == "event_msg",
                       let event = entry["payload"] as? Object, event["type"] as? String == "item_completed",
                       let item = event["item"] as? Object, item["type"] as? String == "UserMessage",
                       let id = item["id"] as? String, let content = item["content"] as? [Object] {
                        let n = content.filter { ["image","local_image","localImage","input_image"].contains($0["type"] as? String ?? "") }.count
                        if n > 0 { index.images[id] = Location(range: previous, count: n) }
                    }
                }
                index.previous = index.offset..<next
                index.offset = next + 1
                line.removeAll(keepingCapacity: false)
                from = stop + 1
            }
            base += UInt64(chunk.count)
            if base - index.offset <= maxLine { line.append(chunk[from...]) }
        }
    }
}
