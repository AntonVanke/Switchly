import Darwin
import Foundation

actor GenerationSpeedMeter {
    private struct Sample: Codable {
        let model: String
        let source: GenerationSpeed.Source
        let start, end, tokens: Int64
        let turn: String?

        // Split a segment crossing an hour proportionally, keeping exact token totals.
        func add(to total: inout GenerationSpeed.Totals, from: Int64, until: Int64) {
            let a = max(from, start), b = min(until, end)
            guard a < b else { return }
            let before = tokens * (a - start) / (end - start)
            let after = tokens * (b - start) / (end - start)
            total.add(after - before, b - a)
        }
    }

    private struct Event: Decodable {
        struct Payload: Decodable {
            struct Item: Decodable {
                let type: String?
                let id: String?
            }
            let type, turn_id, model, to_model, actual_model, response_model, server_model: String?
            struct Usage: Decodable { let output_tokens, reasoning_output_tokens: Int64? }
            let response_id: String?
            let usage: Usage?
            let content_token_count, started_at_ms, completed_at_ms: Int64?
            let item: Item?
        }
        let type: String
        let timestamp: String?
        let payload: Payload

        var time: Int64? {
            guard let timestamp, let value = (try? Date(timestamp, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)))
                ?? (try? Date(timestamp, strategy: .iso8601)) else { return nil }
            return Int64((value.timeIntervalSince1970 * 1000).rounded())
        }
    }

    private struct Span: Codable {
        let turn: String
        let start: Int64
        var end: Int64
        var reported: String?
        var hasOutput: Bool
        var contiguous = true
    }

    private struct Cursor: Codable {
        var offset: Int64 = 0
        var modified = 0.0
        var skipping = false
        var turn: String?
        var selected: String?
        var rerouted: String?
        var samples: [String: Sample] = [:]
        var generated: [String: Sample] = [:]
        var span: Span?

        private static func model(_ value: String?) -> String? {
            guard let value, !value.isEmpty, value.utf8.count <= 96,
                  value.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0)
                      || (97...122).contains($0) || [45, 46, 58, 95].contains($0) }) else { return nil }
            return value
        }

        mutating func consume(_ data: Data, cutoff: Int64, now: Int64) {
            guard let row = try? JSONDecoder().decode(Event.self, from: data) else { return }
            let p = row.payload
            if row.type == "turn_context" {
                if turn != p.turn_id || p.turn_id == nil { rerouted = nil; span = nil }
                turn = p.turn_id
                selected = Self.model(p.model)
                return
            }
            // End at the model's last output, before execution or a delayed usage receipt.
            if row.type == "response_item", let prior = span {
                if ["custom_tool_call","function_call"].contains(p.type ?? ""), let end = row.time, end >= prior.end {
                    span?.end = end
                    span?.hasOutput = true
                }
                return
            }
            if row.type == "token_usage_record" {
                defer { span = nil }
                guard let span, span.contiguous, span.turn == p.turn_id, let id = p.response_id, !id.isEmpty, id.utf8.count <= 160,
                      let count = p.usage?.output_tokens, (1...100_000_000).contains(count),
                      span.hasOutput || p.usage?.reasoning_output_tokens == count,
                      let receipt = row.time, (-50...5000).contains(receipt - span.end),
                      (500...86_400_000).contains(span.end - span.start), span.end > cutoff, span.end <= now + 1000 else { return }
                let route = span.turn == turn ? rerouted : nil
                let requested = Self.model(p.model) ?? (span.turn == turn ? selected : nil)
                generated[id] = Sample(model: span.reported ?? route ?? requested ?? "unknown",
                    source: span.reported != nil ? .reported : route != nil ? .rerouted : requested != nil ? .selected : .unknown,
                    start: span.start, end: span.end, tokens: count, turn: span.turn)
                return
            }
            guard row.type == "event_msg" else { return }
            if ["task_started","task_complete","turn_aborted","stream_error","token_count"].contains(p.type ?? "") {
                span = nil
                return
            }
            let matches = p.turn_id == turn
            if p.type == "model_reroute" || p.type == "model_rerouted" {
                if matches || p.turn_id == nil { rerouted = Self.model(p.to_model) }
                return
            }
            guard p.type == "item_completed", let kind = p.item?.type, kind == "AgentMessage" || kind == "Reasoning",
                  let start = p.started_at_ms, let end = p.completed_at_ms,
                  start > 0, end >= start, end > cutoff, end <= now + 1000 else { return }
            let reported = Self.model(p.server_model ?? p.actual_model ?? p.response_model)
            if let turn = p.turn_id {
                if let prior = span, prior.turn == turn {
                    if !(-10...1500).contains(start - prior.end) { span?.contiguous = false }
                    if kind == "AgentMessage" { span?.hasOutput = true }
                    span?.end = max(end, prior.end)
                    span?.reported = reported ?? prior.reported
                } else {
                    span = Span(turn: turn, start: start, end: end, reported: reported, hasOutput: kind == "AgentMessage")
                }
            }
            guard kind == "AgentMessage", let id = p.item?.id, !id.isEmpty, id.utf8.count <= 160,
                  let count = p.content_token_count, (1...100_000_000).contains(count),
                  (500...86_400_000).contains(end - start) else { return }
            let route = matches ? rerouted : nil
            let requested = matches ? selected : nil
            let model = reported ?? route ?? requested ?? "unknown"
            let source: GenerationSpeed.Source = reported != nil ? .reported :
                route != nil ? .rerouted : requested != nil ? .selected : .unknown
            samples[id + ":" + String(start)] = Sample(model: model, source: source, start: start, end: end, tokens: count, turn: p.turn_id)
        }
    }

    private struct File {
        let path: URL
        let key: String
        let modified: Double
        let size: Int64
    }

    private let home: URL
    private let cache: URL?
    private let byteBudget: Int
    private let calendar: Calendar
    private var cursors: [String: Cursor] = [:]
    private var files: [File] = []
    private var previewSizes = [String: Int64]()
    private var discovered = Date.distantPast
    private var saved = Date.distantPast
    private var dirty = false
    private var lastReport: GenerationSpeed?
    private var streamEvents: GenerationSpeedEvents
    private var lastRead = Date.distantPast
    private static let markers = ["turn_context","model_reroute","model_rerouted","token_usage_record",
        "task_started","task_complete","turn_aborted","stream_error","token_count","custom_tool_call","function_call",
        "AgentMessage","Reasoning"].map { Data(("\"" + $0 + "\"").utf8) }
    private static let maxLine = 1 << 20

    init(home: URL? = nil, cache: URL? = nil, byteBudget: Int = 128 << 20,
         calendar: Calendar = .autoupdatingCurrent) {
        self.home = (home ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex"))
            .resolvingSymlinksInPath()
        self.streamEvents = GenerationSpeedEvents(home: self.home)
        self.cache = cache
        self.byteBudget = max(1, byteBudget)
        self.calendar = calendar
    }

    private static func file(_ path: URL) -> File? {
        var st = stat()
        guard lstat(path.path, &st) == 0, st.st_mode & S_IFMT == S_IFREG, st.st_uid == getuid() else { return nil }
        let key = "\(st.st_dev):\(st.st_ino):\(st.st_birthtimespec.tv_sec):\(st.st_birthtimespec.tv_nsec)"
        let modified = Double(st.st_mtimespec.tv_sec) + 1e-9 * Double(st.st_mtimespec.tv_nsec)
        return File(path: path, key: key, modified: modified, size: st.st_size)
    }

    private func discover(_ now: Date, since: Int64) {
        var seen = Set<String>()
        files.removeAll(keepingCapacity: true)
        for folder in ["sessions", "archived_sessions"] {
            let dir = home.appendingPathComponent(folder)
            var info = stat()
            guard lstat(dir.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
                  let entries = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: [],
                                                              options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
            for case let path as URL in entries {
                if Task.isCancelled { return }
                guard path.pathExtension == "jsonl", path.lastPathComponent.hasPrefix("rollout-"),
                      let f = Self.file(path), f.modified >= Double(since)/1000, seen.insert(f.key).inserted else { continue }
                files.append(f)
            }
        }
        files.sort { $0.modified > $1.modified }
        for key in cursors.keys where !seen.contains(key) {
            cursors[key] = nil
            dirty = true
        }
        discovered = now
    }

    private func scan(_ file: File, cursor: inout Cursor, budget: inout Int, cutoff: Int64, now: Int64) {
        let fd = open(file.path.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { return }
        defer { Darwin.close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == getuid(),
              file.key == "\(info.st_dev):\(info.st_ino):\(info.st_birthtimespec.tv_sec):\(info.st_birthtimespec.tv_nsec)" else { return }

        var bytes = [UInt8](repeating: 0, count: min(512 << 10, budget))
        var partial = Data()
        let initial = cursor.offset
        var offset = initial
        var skip = cursor.skipping
        while offset < file.size && budget > 0 && !Task.isCancelled {
            // Only checkpoint a complete record. Never cache partial message text.
            let requested = min(bytes.count, Int(file.size - offset))
            let n = bytes.withUnsafeMutableBytes { pread(fd, $0.baseAddress, requested, offset) }
            if n < 0 && errno == EINTR { continue }
            guard n > 0 else { break }
            bytes.withUnsafeBufferPointer { block in
                let base = block.baseAddress!
                var i = 0
                while i < n {
                    let end = memchr(base + i, 10, n - i).map { base.distance(to: $0.assumingMemoryBound(to: UInt8.self)) } ?? n
                    if partial.count + end - i > Self.maxLine {
                        skip = true
                        partial.removeAll(keepingCapacity: true)
                    }
                    if !skip {
                        let prefixEnd = min(end, i + max(0, 512 - partial.count))
                        partial.append(base + i, count: prefixEnd - i)
                        if partial.count >= 512 || end < n {
                            if !Self.markers.contains(where: { partial.range(of: $0) != nil }) {
                                skip = true
                            } else {
                                partial.append(base + prefixEnd, count: end - prefixEnd)
                            }
                        }
                    }
                    if end < n {
                        if !skip { cursor.consume(partial, cutoff: cutoff, now: now) }
                        partial.removeAll(keepingCapacity: true)
                        skip = false
                        cursor.offset = offset + Int64(end + 1)
                    }
                    i = end + 1
                }
            }
            offset += Int64(n)
            budget -= n
            if skip { cursor.offset = offset }
            cursor.skipping = skip
            if cursor.offset == initial && offset < file.size { budget = max(budget, 1) }
        }
        cursor.modified = file.modified
        if initial != cursor.offset { dirty = true }
    }

    func read(now: Date = Date()) -> GenerationSpeed {
        if let lastReport, now >= lastRead, now.timeIntervalSince(lastRead) < 0.15 { return lastReport }
        if lastReport == nil, let cache, let info = Self.file(cache), info.size <= 16 << 20,
           let data = try? Data(contentsOf: cache), let restored = try? JSONDecoder().decode([String: Cursor].self, from: data) {
            cursors = restored
        }
        let ms = Int64(now.timeIntervalSince1970 * 1000)
        let hour: Int64 = 3_600_000
        let current = calendar.dateInterval(of: .hour, for: now)?.start ?? now
        let first = Int64(current.timeIntervalSince1970) * 1000 - 23 * hour
        let cutoff = first - 7 * 24 * hour
        if now.timeIntervalSince(discovered) >= 1 || now < discovered { discover(now, since: cutoff) }
        var budget = byteBudget
        var pending = false
        var previews = 3
        for f in files {
            if Task.isCancelled { break }
            guard let item = Self.file(f.path), item.key == f.key else {
                if cursors.removeValue(forKey: f.key) != nil { dirty = true }
                continue
            }
            var cursor = cursors[f.key] ?? Cursor()
            if cursor.offset < 0 || cursor.offset > item.size ||
                (cursor.offset == item.size && cursor.modified != item.modified) {
                cursor = Cursor()
                dirty = true
            }
            if cursor.offset < item.size {
                if budget > 0 {
                    scan(item, cursor: &cursor, budget: &budget, cutoff: cutoff, now: ms)
                    cursors[item.key] = cursor
                }
                if budget <= 0 && cursor.offset < item.size {
                    pending = true
                    // Surface recent counters while the sequential cursor catches up. The same ids
                    // are overwritten by the full scan, which also restores the full model context.
                    if previews > 0, item.modified >= now.timeIntervalSince1970 - 3600,
                       previewSizes[item.key] != item.size {
                        previews -= 1
                        var tailBudget = 2 << 20
                        let offset = max(0, item.size - Int64(tailBudget))
                        var tail = Cursor(offset: offset, skipping: offset > 0)
                        scan(item, cursor: &tail, budget: &tailBudget, cutoff: cutoff, now: ms)
                        cursor.samples.merge(tail.samples) { old, _ in old }
                        cursor.generated.merge(tail.generated) { old, _ in old }
                        cursors[item.key] = cursor
                        previewSizes[item.key] = item.size
                    }
                } else { previewSizes[item.key] = nil }
            }
        }
        let rows = summarize(\.samples, now: ms, first: first, cutoff: cutoff, pending: pending)
        let output = summarize(\.generated, now: ms, first: first, cutoff: cutoff, pending: pending)
        let labels = (0..<24).map { i -> String in
            let time = Date(timeIntervalSince1970: Double(first / 1000) + Double(i) * 3600)
            return String(format: "%02d:00", calendar.component(.hour, from: time))
        }
        let report = GenerationSpeed(hourStart: first / 1000, labels: labels, indexing: pending, models: rows,
                                     generated: output.isEmpty ? nil : output).overlay(streamEvents.read(at: ms))
        lastRead = now
        lastReport = report
        if !pending && (saved == .distantPast || now.timeIntervalSince(saved) >= 5) { save(now) }
        return report
    }

    private func summarize(_ field: WritableKeyPath<Cursor, [String: Sample]>, now ms: Int64, first: Int64,
                           cutoff: Int64, pending: Bool) -> [GenerationSpeed.Model] {
        let hour: Int64 = 3_600_000
        var models = [String: GenerationSpeed.Model]()
        var included = Set<String>()
        var windows = [String: String]()
        for key in cursors.keys {
            guard let entries = cursors[key]?[keyPath: field], !entries.isEmpty else { continue }
            for (id, sample) in entries {
                if sample.end <= cutoff {
                    cursors[key]?[keyPath: field][id] = nil
                    dirty = true
                    continue
                }
                guard sample.end <= ms, included.insert(id).inserted else { continue }
                var model = models[sample.model] ?? .init(id: sample.model)
                if sample.end > model.lastAt {
                    model.lastAt = sample.end
                    model.source = sample.source
                    if sample.end > first { windows[sample.model] = key }
                }
                sample.add(to: &model.history, from: cutoff, until: first)
                if sample.end > first {
                    sample.add(to: &model.day, from: first, until: ms)
                    sample.add(to: &model.recent, from: ms - 900_000, until: ms)
                    let lower = max(0, Int((sample.start - first)/hour))
                    let upper = min(23, Int((sample.end - first - 1)/hour))
                    if lower <= upper {
                        for slot in lower...upper {
                            let start = first + Int64(slot) * hour
                            sample.add(to: &model.hours[slot], from: start, until: start + hour)
                        }
                    }
                }
                models[sample.model] = model
            }
        }
        // Weight short bursts by generation time. Never blend concurrent conversations or idle gaps.
        for (model, window) in windows {
            guard let entries = cursors[window]?[keyPath: field], let end = models[model]?.lastAt else { continue }
            let recent = entries.values.filter { $0.model == model && $0.end <= end && $0.end > end - 12_000 }
                .sorted { $0.end > $1.end }
            var elapsed: Int64 = 0, weighted = 0.0, segments = 0
            var nextStart = end
            for sample in recent {
                guard sample.turn == recent.first?.turn, nextStart >= sample.end, nextStart - sample.end <= 4000,
                      elapsed < 6000 else { break }
                let duration = sample.end - sample.start
                let weight = min(duration, 6000 - elapsed, sample.end - (end - 12_000))
                weighted += Double(sample.tokens) * Double(weight) / Double(duration)
                elapsed += weight
                segments += 1
                nextStart = sample.start
            }
            if elapsed > 0 {
                models[model]?.latest = 1000 * weighted / Double(elapsed)
                models[model]?.sampleCount = segments
            }
        }
        var rows = [GenerationSpeed.Model]()
        for item in models.values {
            var row = item
            if !pending && item.history.segments >= 5 && item.history.tokens >= 200 {
                row.baseline = item.history.rate
                if let base = row.baseline, item.recent.segments >= 3, item.recent.tokens >= 100,
                   let rate = item.recent.rate { row.slower = rate < base * 0.8 }
            }
            rows.append(row)
        }
        rows.sort { left, right in
            if left.lastAt == right.lastAt { return left.id < right.id }
            return left.lastAt > right.lastAt
        }
        return rows
    }

    private func save(_ now: Date) {
        guard dirty, let cache, let data = try? JSONEncoder().encode(cursors), data.count <= 16 << 20 else { return }
        let directory = cache.deletingLastPathComponent()
        let tmp = directory.appendingPathComponent(".speed-" + UUID().uuidString)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            guard FileManager.default.createFile(atPath: tmp.path, contents: data, attributes: [.posixPermissions: 0o600]) else { return }
            defer { try? FileManager.default.removeItem(at: tmp) }
            if rename(tmp.path, cache.path) == 0 { dirty = false; saved = now }
        } catch { return }
    }
}

extension GenerationSpeed {
    func overlay(_ reading: GenerationStream.Reading?) -> Self {
        guard let reading, reading.at > (mostRecent?.lastAt ?? 0) else { return self }
        func preview(_ rows: [Model]) -> [Model] {
            var updated = rows.filter { $0.id != reading.model }
            var model = rows.first(where: { $0.id == reading.model }) ?? Model(id: reading.model)
            if model.id != "unknown" { model.source = .selected }
            model.latest = reading.rate
            model.estimating = true
            model.sampleCount = nil
            model.lastAt = reading.at
            updated.insert(model, at: 0)
            return updated
        }
        return Self(hourStart: hourStart, labels: labels, indexing: indexing,
                    models: preview(models), generated: generated.map(preview))
    }
}
