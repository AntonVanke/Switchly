import Darwin
import Foundation

/// One reader for the two dashboards. Titles and turn previews stay in memory.
actor SessionUsageMeter {
    private let index: DesktopIndex
    private var readers = [String: Reader]()
    private var readingZone: TimeZone?
    private var lastReport: SessionUsageReport?
    private var revision = UUID().uuidString

    init(home: URL? = nil) {
        index = DesktopIndex(home: home ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex"))
    }

    func read(now: Date = .now, timeZone: TimeZone = .current) -> (report: SessionUsageReport, revision: String) {
        if readingZone != timeZone {
            readers.removeAll()
            readingZone = timeZone
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let first = calendar.date(byAdding: .day, value: -89, to: calendar.startOfDay(for: now))!
        let today = UsageDay.key(now, timeZone: timeZone)
        let threads = index.rows("state_5.sqlite", """
            SELECT id,substr(coalesce(nullif(name,''),title),1,180),cwd,project_id
            FROM threads WHERE \(DesktopIndex.visible) AND updated_at>=\(Int(first.timeIntervalSince1970))
            ORDER BY updated_at DESC,id DESC
            """)
        let projects = DesktopProjects(home: index.home)
        var result = SessionUsageReport(today: today, partial: false, sessions: [])
        if threads.isEmpty {
            result.partial = index.rows("state_5.sqlite", "SELECT count(*) FROM threads WHERE \(DesktopIndex.visible)").isEmpty
        }
        let visible = Set(threads.map { $0[0] })
        readers = readers.filter { visible.contains($0.key) }
        for thread in threads {
            let id = thread[0]
            guard let file = index.file(id) else { result.partial = true; continue }
            var reader = readers.removeValue(forKey: id) ?? Reader(zone: timeZone)
            do {
                try reader.scan(file: file, id: id)
            } catch {
                result.partial = true
                continue
            }
            result.partial = result.partial || reader.partial
            var turns = reader.turns.values.filter { $0.timestamp >= Int64(first.timeIntervalSince1970 * 1000) }
            if !turns.isEmpty && reader.needsTitles {
                // Use the desktop's first user item, never a context block from the rollout.
                for row in index.rows(DesktopIndex.history, """
                    SELECT t.turn_id,substr(json_extract(i.item_json,'$.content[0].text'),1,96)
                    FROM thread_turns t JOIN thread_items i ON t.thread_id=i.thread_id AND t.first_user_item_id=i.item_id
                    WHERE t.thread_id=? AND i.item_type='userMessage' AND json_valid(i.item_json)
                    """, id) {
                    reader.titles[row[0]] = Self.label(row[1])
                }
                reader.needsTitles = false
            }
            readers[id] = reader
            guard !turns.isEmpty else { continue }
            for i in turns.indices {
                turns[i].title = reader.titles[turns[i].id] ?? ""
            }
            turns.removeAll { $0.day > today }
            guard !turns.isEmpty else { continue }
            turns.sort { ($0.timestamp, $0.id) > ($1.timestamp, $1.id) }
            let project = projects.project(id, id: thread[3], directory: thread[2])?.name
            let title = Self.label(thread[1])
            result.sessions.append(SessionUsageRow(id: id, title: title.isEmpty ? "未命名会话" : title,
                project: project ?? "未归入项目", turns: turns))
        }
        if result != lastReport {
            revision = UUID().uuidString
            lastReport = result
        }
        return (result, revision)
    }

    private static func label(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private struct Counts: Decodable {
        let total_tokens: Int64
        let input_tokens: Int64?
        let cached_input_tokens: Int64?
        let output_tokens: Int64?
    }
    private struct Record: Decodable {
        struct Info: Decodable {
            let total_token_usage: Counts?
            let last_token_usage: Counts?
        }
        struct Payload: Decodable {
            let id: String?
            let type: String?
            let forked_from_id: String?
            let subagent_history_start_ordinal: Int?
            let turn_id: String?
            let info: Info?
        }
        let type: String
        let timestamp: String?
        let payload: Payload
    }

    private struct Reader {
        let zone: TimeZone
        var turns = [String: SessionUsageTurn]()
        var titles = [String: String]()
        var needsTitles = false
        var partial = false
        var inode: ino_t?
        var offset: UInt64 = 0
        var modified = ""
        var anchor = Data()
        var ordinal = 0
        var firstOwned = 0
        var turnID: String?
        var prior: Counts?

        mutating func scan(file: URL, id: String) throws {
            let fd = open(file.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard fd >= 0 else { throw CocoaError(.fileReadUnknown) }
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            defer { try? handle.close() }
            var st = stat()
            guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG, st.st_uid == getuid() else {
                throw CocoaError(.fileReadNoPermission)
            }
            let size = UInt64(st.st_size)
            let stamp = "\(st.st_mtimespec.tv_sec).\(st.st_mtimespec.tv_nsec)"
            if st.st_ino == inode && size == offset && modified == stamp { return }
            // Compaction can replace the file or rewrite it in place.
            if inode != st.st_ino || size <= offset {
                self = Reader(zone: zone)
            } else if !anchor.isEmpty {
                try handle.seek(toOffset: offset - UInt64(anchor.count))
                if try handle.read(upToCount: anchor.count) != anchor { self = Reader(zone: zone) }
            }
            inode = st.st_ino
            modified = stamp
            try handle.seek(toOffset: offset)
            var position = offset
            var line = Data()
            let decoder = JSONDecoder()
            while position < size, let block = try handle.read(upToCount: Int(min(256 << 10, size - position))) {
                var start = block.startIndex
                while start < block.endIndex {
                    let end = block[start...].firstIndex(of: 10) ?? block.endIndex
                    // Skip the body of large attachments and command output.
                    let limit = ordinal == 0 ? 2 << 20 : 512 << 10
                    if line.count < limit { line.append(block[start..<min(end, start + limit - line.count)]) }
                    if end < block.endIndex {
                        try consume(line, id: id, decoder: decoder)
                        ordinal += 1
                        offset = position + UInt64(end + 1)
                        line.removeAll(keepingCapacity: true)
                    }
                    start = end + 1
                }
                position += UInt64(block.count)
            }
            let length = min(offset, 256)
            try handle.seek(toOffset: offset - length)
            anchor = try handle.read(upToCount: Int(length)) ?? Data()
        }

        private mutating func consume(_ line: Data, id: String, decoder: JSONDecoder) throws {
            if ordinal == 0 {
                let meta = try decoder.decode(Record.self, from: line)
                guard meta.type == "session_meta", meta.payload.id == id else { throw CocoaError(.fileReadCorruptFile) }
                if let first = meta.payload.subagent_history_start_ordinal, first >= 0 { firstOwned = first }
                else if meta.payload.forked_from_id != nil { throw CocoaError(.fileReadCorruptFile) }
                return
            }
            guard ordinal >= firstOwned else { return }
            let head = line.prefix(384)
            guard head.range(of: Self.context) != nil || head.range(of: Self.started) != nil ||
                  head.range(of: Self.count) != nil else { return }
            guard let event = try? decoder.decode(Record.self, from: line) else { partial = true; return }
            if event.type == "turn_context" || (event.type == "event_msg" && event.payload.type == "task_started") {
                turnID = event.payload.turn_id
                return
            }
            guard event.type == "event_msg", event.payload.type == "token_count",
                  let info = event.payload.info, let total = info.total_token_usage, total.total_tokens > 0 else { return }
            let before = prior
            if let before, total.total_tokens <= before.total_tokens {
                if total.total_tokens < before.total_tokens { partial = true }
                return
            }
            prior = total
            guard let turnID, let stamp = event.timestamp,
                  let date = (try? Date(stamp, strategy: .iso8601.year().month().day().time(includingFractionalSeconds: true).timeZone(separator: .colon)))
                      ?? (try? Date(stamp, strategy: .iso8601)) else { partial = true; return }
            // The first cumulative reading may include an entire compacted history.
            let end: Counts
            if before != nil { end = total }
            else if let last = info.last_token_usage, (0...total.total_tokens).contains(last.total_tokens) {
                end = last
                if total.total_tokens != last.total_tokens { partial = true }
            } else { partial = true; return }
            let delta = end.total_tokens - (before?.total_tokens ?? 0)
            guard delta > 0 else { return }
            func difference(_ key: KeyPath<Counts, Int64?>) -> Int64? {
                guard let n = end[keyPath: key], n >= 0 else { return nil }
                if let before {
                    guard let start = before[keyPath: key], start >= 0, n >= start else { return nil }
                    return n - start
                }
                return n
            }
            let ms = Int64((date.timeIntervalSince1970 * 1000).rounded())
            let day = UsageDay.key(date, timeZone: zone)
            let key = day + turnID
            var turn = turns[key] ?? SessionUsageTurn(id: turnID, title: "", timestamp: ms, day: day,
                                                        tokens: 0, input: 0, cached: 0, output: 0)
            if turns[key] == nil { needsTitles = true }
            turn.timestamp = max(ms, turn.timestamp)
            if let input = difference(\.input_tokens), let output = difference(\.output_tokens),
               input <= delta, delta - input == output {
                let cached = difference(\.cached_input_tokens).flatMap { $0 <= input ? $0 : nil }
                turn.add(tokens: delta, input: input, cached: cached, output: output)
            } else {
                turn.add(tokens: delta, input: nil, cached: nil, output: nil)
            }
            turns[key] = turn
        }

        private static let context = Data("\"turn_context\"".utf8)
        private static let started = Data("\"task_started\"".utf8)
        private static let count = Data("\"token_count\"".utf8)
    }
}
