import Darwin
import Foundation

struct LocalUsageReading: Codable, Equatable, Sendable {
    let tokens: Int64
    let dayStart: Date
    let updatedAt: Date
    let isAvailable: Bool
    let isCatchingUp: Bool
    let hasGaps: Bool
}

/// Today's on-device estimate across Codex sessions. A rollout's creator can
/// differ from the account paying for a resumed turn, so it carries no account label.
actor LocalUsageMeter {
    nonisolated let cachedReading: LocalUsageReading?
    private let home: URL
    private let cacheURL: URL?
    private var restored = [UUID: Cursor]()
    private var lastEstimate: LocalUsageReading?
    private var needsSave = true
    private var lastSavedAt: Date?
    private let byteBudget: Int
    private let timeZone: TimeZone?
    private var start: Date?
    private var lastDiscovery: Date?
    private var files: [UUID: URL] = [:]
    private var cursors: [UUID: Cursor] = [:]
    private var discovery: [FileManager.DirectoryEnumerator] = []
    private var available = false
    private var discoveryGap = false
    private static let chunkSize = 128 * 1024
    private static let lineLimit = 512 * 1024

    init(home: URL? = nil, byteBudget: Int = 8 * 1024 * 1024, timeZone: TimeZone? = nil,
         cacheURL: URL? = nil, now: Date = Date()) {
        let source = (home ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex"))
            .resolvingSymlinksInPath().standardizedFileURL
        self.home = source
        self.byteBudget = max(1, byteBudget)
        self.timeZone = timeZone
        self.cacheURL = cacheURL
        let day = Self.day(containing: now, timeZone: timeZone)
        let cache = cacheURL.flatMap { Checkpoint.load($0, source: source, day: day, now: now) }
        cachedReading = cache?.reading
        lastEstimate = cache?.reading
        if let cache {
            restored = cache.cursors
            start = day.start
            lastSavedAt = cache.reading.updatedAt
            needsSave = false
        }
    }

    private static func day(containing date: Date, timeZone: TimeZone?) -> DateInterval {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone ?? .current
        return calendar.dateInterval(of: .day, for: date)!
    }

    private var lastSample: (at: ContinuousClock.Instant, reading: LocalUsageReading)?

    func sample() -> LocalUsageReading {
        if let lastSample, !lastSample.reading.isCatchingUp, lastSample.at.duration(to: .now) < .seconds(2),
           Calendar.current.isDateInToday(lastSample.reading.dayStart) {
            return lastSample.reading
        }
        let reading = read()
        lastSample = (.now, reading)
        return reading
    }

    func read(now: Date = Date()) -> LocalUsageReading {
        let day = Self.day(containing: now, timeZone: timeZone)
        if day.start != start {
            start = day.start
            lastDiscovery = nil
            discovery.removeAll()
            files.removeAll()
            cursors.removeAll()
            restored.removeAll()
            lastEstimate = nil
            lastSavedAt = nil
            needsSave = true
            available = false
            discoveryGap = false
        }
        // Old sessions can receive new work. Rediscover by file modification
        // time rather than assuming the directory's creation date is the usage day.
        if discovery.isEmpty, now.timeIntervalSince(lastDiscovery ?? .distantPast) >= 5 {
            beginDiscovery()
            lastDiscovery = now
        }
        discover(dayStart: day.start)
        var budget = byteBudget
        var pending = !discovery.isEmpty
        // Stable scan order allows later polls to continue within a fixed I/O budget.
        for (id, url) in files.sorted(by: { $0.key.uuidString < $1.key.uuidString }) {
            var st = stat()
            guard lstat(url.path, &st) == 0, st.st_mode & S_IFMT == S_IFREG else {
                if cursors.removeValue(forKey: id) != nil { needsSave = true }
                continue
            }
            let size = Int64(st.st_size)
            let old = cursors[id] ?? restored.removeValue(forKey: id)
            var cursor = old ?? Cursor()
            if cursor.fileID != st.st_ino || cursor.device != st.st_dev || size < cursor.offset ||
                (size == cursor.offset && cursor.modified != nil && cursor.modified != modified(st)) {
                cursor = Cursor()
            }
            cursor.fileID = st.st_ino
            cursor.device = st.st_dev
            if cursor.offset < size {
                if budget > 0 && !Task.isCancelled {
                    readFile(url, size: size, day: day, budget: &budget, cursor: &cursor)
                }
                if cursor.offset < size && !cursor.unreadable { pending = true }
            }
            cursor.modified = modified(st)
            if old?.offset != cursor.offset || old?.fileID != cursor.fileID || old?.device != cursor.device ||
                old?.modified != cursor.modified || old?.unreadable != cursor.unreadable { needsSave = true }
            cursors[id] = cursor
        }
        if discovery.isEmpty && !restored.isEmpty {
            restored.removeAll()
            needsSave = true
        }
        let total = cursors.values.reduce(Int64(0)) { saturatingSum($0, $1.tokens) }
        if pending, available, let lastEstimate, !lastEstimate.isCatchingUp || lastEstimate.tokens > total {
            return LocalUsageReading(tokens: lastEstimate.tokens, dayStart: day.start, updatedAt: lastEstimate.updatedAt,
                                     isAvailable: true, isCatchingUp: true, hasGaps: lastEstimate.hasGaps)
        }
        let reading = LocalUsageReading(tokens: total, dayStart: day.start, updatedAt: now, isAvailable: available,
                                        isCatchingUp: pending, hasGaps: discoveryGap || cursors.values.contains { $0.hasGaps || $0.unreadable })
        if available && !Task.isCancelled {
            if lastEstimate?.hasGaps != reading.hasGaps || lastEstimate?.isCatchingUp != pending { needsSave = true }
            lastEstimate = reading
            if !pending || now.timeIntervalSince(lastSavedAt ?? .distantPast) >= 5 { saveProgress() }
        }
        return reading
    }

    func saveProgress() {
        guard needsSave, restored.isEmpty, let cacheURL, let reading = lastEstimate,
              reading.tokens == cursors.values.reduce(Int64(0), { saturatingSum($0, $1.tokens) }) else { return }
        let checkpoint = Checkpoint(source: home.path, reading: reading, cursors: cursors)
        if checkpoint.save(to: cacheURL) {
            needsSave = false
            lastSavedAt = reading.updatedAt
        }
    }

    private func beginDiscovery() {
        available = false
        for name in ["sessions", "archived_sessions"] {
            let dir = home.appendingPathComponent(name)
            var st = stat()
            guard lstat(dir.path, &st) == 0, st.st_mode & S_IFMT == S_IFDIR else { continue }
            guard let enumerator = FileManager.default.enumerator(at: dir,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                options: [.skipsHiddenFiles, .skipsPackageDescendants]) else {
                discoveryGap = true
                continue
            }
            available = true
            discovery.append(enumerator)
        }
    }

    private func discover(dayStart: Date) {
        var remaining = 3_000
        while remaining > 0, let enumerator = discovery.last, !Task.isCancelled {
            guard let url = enumerator.nextObject() as? URL else { discovery.removeLast(); continue }
            remaining -= 1
            let name = url.lastPathComponent
            guard name.hasPrefix("rollout-"), url.pathExtension == "jsonl",
                  let id = UUID(uuidString: String(url.deletingPathExtension().lastPathComponent.suffix(36))) else { continue }
            var st = stat()
            guard lstat(url.path, &st) == 0, st.st_mode & S_IFMT == S_IFREG,
                  modified(st) >= dayStart else { continue }
            if let old = files[id], old != url {
                var other = stat()
                if lstat(old.path, &other) == 0, other.st_mode & S_IFMT == S_IFREG,
                   other.st_size > st.st_size || (other.st_size == st.st_size && old.path < url.path) { continue }
            }
            files[id] = url
        }
    }

    private func readFile(_ url: URL, size: Int64, day: DateInterval, budget: inout Int, cursor: inout Cursor) {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { cursor.unreadable = true; return }
        defer { Darwin.close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG,
              st.st_uid == getuid(), st.st_ino == cursor.fileID, st.st_dev == cursor.device else {
            cursor.unreadable = true
            return
        }
        cursor.unreadable = false
        var buffer = [UInt8](repeating: 0, count: min(Self.chunkSize, budget))
        while cursor.offset < size, budget > 0, !Task.isCancelled {
            let length = min(buffer.count, budget, Int(size - cursor.offset))
            let n = buffer.withUnsafeMutableBytes { pread(fd, $0.baseAddress, length, cursor.offset) }
            if n < 0 && errno == EINTR { continue }
            guard n > 0 else { cursor.unreadable = n < 0; break }
            cursor.offset += Int64(n)
            budget -= n
            buffer.withUnsafeBufferPointer { bytes in
                var at = 0
                while at < n {
                    let end = memchr(bytes.baseAddress! + at, 10, n - at)
                        .map { bytes.baseAddress!.distance(to: $0.assumingMemoryBound(to: UInt8.self)) } ?? n
                    if !cursor.oversized && !cursor.skipLine {
                        let prefixEnd = min(end, at + max(0, 384 - cursor.partial.count))
                        cursor.partial.append(bytes.baseAddress! + at, count: prefixEnd - at)
                        if cursor.ordinal > 0, cursor.partial.count >= 384,
                           cursor.partial.prefix(384).range(of: Self.marker) == nil {
                            cursor.skipLine = true
                            cursor.partial.removeAll(keepingCapacity: true)
                        } else if cursor.partial.count + end - prefixEnd <= Self.lineLimit {
                            cursor.partial.append(bytes.baseAddress! + prefixEnd, count: end - prefixEnd)
                        } else {
                            cursor.oversized = true
                            cursor.partial.removeAll(keepingCapacity: false)
                        }
                    }
                    if end < n {
                        if !cursor.oversized && !cursor.skipLine { consume(day: day, cursor: &cursor) }
                        else if cursor.ordinal == 0 { cursor.ignoreFile = true; cursor.hasGaps = true }
                        cursor.partial.removeAll(keepingCapacity: true)
                        cursor.oversized = false
                        cursor.skipLine = false
                        cursor.ordinal += 1
                        cursor.committed = cursor.offset - Int64(n - end - 1)
                    }
                    at = end + 1
                }
            }
            if cursor.ignoreFile { cursor.offset = size; cursor.committed = size; break }
        }
    }

    private static let marker = Data("\"token_count\"".utf8)

    private func consume(day: DateInterval, cursor: inout Cursor) {
        guard !cursor.ignoreFile else { return }
        if cursor.ordinal == 0 {
            guard let row = try? JSONDecoder().decode(MetadataLine.self, from: cursor.partial),
                  row.type == "session_meta" else {
                cursor.hasGaps = true; cursor.ignoreFile = true; return
            }
            if let first = row.payload.subagent_history_start_ordinal, first >= 0 { cursor.firstOwned = first }
            else if row.payload.forked_from_id != nil {
                // Older forks can replay a parent's events with new timestamps.
                cursor.hasGaps = true; cursor.ignoreFile = true
            }
            return
        }
        guard cursor.ordinal >= cursor.firstOwned,
              cursor.partial.prefix(384).range(of: Self.marker) != nil,
              let row = try? JSONDecoder().decode(CountLine.self, from: cursor.partial),
              row.type == "event_msg", row.payload.type == "token_count",
              let info = row.payload.info, let total = info.total_token_usage?.total_tokens, total >= 0 else { return }
        if let prior = cursor.total, total <= prior {
            if total < prior { cursor.hasGaps = true }
            return
        }
        let prior = cursor.total
        cursor.total = total
        guard let time = (try? Date(row.timestamp, strategy: .iso8601.year().month().day().time(includingFractionalSeconds: true).timeZone(separator: .colon)))
                ?? (try? Date(row.timestamp, strategy: .iso8601)) else { cursor.hasGaps = true; return }
        guard time >= day.start && time < day.end else { return }
        let delta: Int64
        if let prior { delta = total - prior }
        else if let last = info.last_token_usage?.total_tokens, (0...total).contains(last) { delta = last }
        else { cursor.hasGaps = true; return }
        cursor.tokens = saturatingSum(cursor.tokens, delta)
    }

    private struct Checkpoint: Codable {
        var version = 1
        let source: String
        let reading: LocalUsageReading
        var cursors: [UUID: Cursor]

        static func load(_ file: URL, source: URL, day: DateInterval, now: Date) -> Self? {
            let fd = open(file.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard fd >= 0 else { return nil }
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            defer { try? handle.close() }
            var info = stat()
            let limit = 16 * 1024 * 1024
            guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == getuid(), info.st_size <= limit,
                  let data = try? handle.read(upToCount: limit + 1), data.count <= limit,
                  var cache = try? JSONDecoder().decode(Self.self, from: data),
                  cache.version == 1, cache.source == source.path, cache.reading.isAvailable,
                  cache.reading.dayStart == day.start,
                  cache.reading.updatedAt >= day.start, cache.reading.updatedAt <= now else { return nil }
            var total: Int64 = 0
            for id in cache.cursors.keys {
                guard var cursor = cache.cursors[id], cursor.committed >= 0, cursor.firstOwned >= 0,
                      cursor.ordinal >= 0, cursor.tokens >= 0, (cursor.total ?? 0) >= cursor.tokens,
                      cursor.fileID != nil, cursor.device != nil else { return nil }
                total = saturatingSum(total, cursor.tokens)
                cursor.offset = cursor.committed
                cache.cursors[id] = cursor
            }
            return total == cache.reading.tokens ? cache : nil
        }

        func save(to url: URL) -> Bool {
            let fm = FileManager.default
            let directory = url.deletingLastPathComponent()
            let temp = directory.appendingPathComponent(".local-usage-" + UUID().uuidString)
            do {
                let bytes = try JSONEncoder().encode(self)
                try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                guard fm.createFile(atPath: temp.path, contents: bytes, attributes: [.posixPermissions: 0o600]) else { return false }
                defer { try? fm.removeItem(at: temp) }
                return rename(temp.path, url.path) == 0
            } catch { return false }
        }
    }

    private struct Cursor: Codable {
        // Only complete lines advance the persisted checkpoint. The unfinished line is reread from disk.
        enum CodingKeys: String, CodingKey {
            case device, fileID, modified, committed, ordinal, firstOwned, total, tokens, ignoreFile, hasGaps, unreadable
        }
        var committed: Int64 = 0
        var device: dev_t?
        var fileID: ino_t?
        var modified: Date?
        var offset: Int64 = 0
        var ordinal = 0
        var firstOwned = 0
        var total: Int64?
        var tokens: Int64 = 0
        var partial = Data()
        var oversized = false
        var skipLine = false
        var unreadable = false
        var ignoreFile = false
        var hasGaps = false
    }

    private struct MetadataLine: Decodable {
        let type: String
        let payload: Identity
        struct Identity: Decodable {
            let forked_from_id: String?
            let subagent_history_start_ordinal: Int?
        }
    }

    private struct CountLine: Decodable {
        let type: String
        let timestamp: String
        let payload: Event
        struct Event: Decodable { let type: String; let info: Usage? }
        struct Usage: Decodable { let total_token_usage: Count?; let last_token_usage: Count? }
        struct Count: Decodable { let total_tokens: Int64? }
    }
}

private func modified(_ file: stat) -> Date {
    Date(timeIntervalSince1970: Double(file.st_mtimespec.tv_sec) + Double(file.st_mtimespec.tv_nsec) / 1e9)
}

private func saturatingSum(_ a: Int64, _ b: Int64) -> Int64 {
    a > Int64.max - b ? .max : a + b
}
