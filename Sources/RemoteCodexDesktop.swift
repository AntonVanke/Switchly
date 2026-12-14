import Foundation
import SQLite3

struct DesktopIndex {
    let home: URL

    func rows(_ file: String, _ sql: String, _ argument: String? = nil) -> [[String]] {
        let path = home.appendingPathComponent(file).path
        var db: OpaquePointer?
        defer { if let db { sqlite3_close(db) } }
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX | SQLITE_OPEN_NOFOLLOW, nil) == SQLITE_OK else { return [] }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(statement) }
        if let argument {
            sqlite3_bind_text(statement, 1, argument, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
        }
        var result: [[String]] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            result.append((0..<sqlite3_column_count(statement)).map {
                sqlite3_column_text(statement, $0).map { String(cString: $0) } ?? ""
            })
        }
        return result
    }

    static let settings = ".codex-global-state.sqlite"

    func file(_ thread: String) -> URL? {
        guard UUID(uuidString: thread) != nil,
              let path = rows("state_5.sqlite", """
              SELECT rollout_path FROM threads WHERE id=? AND \(Self.visible)
              """, thread).first?.first else { return nil }
        return file(thread, path: path)
    }

    func file(_ thread: String, path: String) -> URL? {
        guard UUID(uuidString: thread) != nil else { return nil }
        let sessions = home.appendingPathComponent("sessions", isDirectory: true)
        let base = sessions.resolvingSymlinksInPath().standardizedFileURL
        let candidate = DesktopProjects.normalized(path)
        let local = candidate.hasPrefix("/private/var/") ? String(candidate.dropFirst("/private".count)) : candidate
        guard path.hasPrefix("/"), [sessions.path, base.path].contains(where: { local.hasPrefix($0 + "/") || candidate.hasPrefix($0 + "/") }) else { return nil }
        let file = URL(fileURLWithPath: candidate, isDirectory: false).resolvingSymlinksInPath().standardizedFileURL
        guard file.path.hasPrefix(base.path + "/"), file.pathExtension == "jsonl",
              file.lastPathComponent.hasPrefix("rollout-"), file.lastPathComponent.contains(thread) else { return nil }
        return file
    }
}

struct DesktopProjects: Sendable {
    // Project membership comes from metadata. Resolving symlinks here can open a protected folder.
    static func normalized(_ path: String) -> String {
        var parts: [Substring] = []
        for part in path.split(separator: "/") where part != "." {
            if part == ".." { _ = parts.popLast() }
            else { parts.append(part) }
        }
        return "/" + parts.joined(separator: "/")
    }

    static func matchesRoute(_ url: URL?, threadID: String, requireExplicit: Bool = false) -> Bool {
        guard let url else { return !requireExplicit }
        if url.scheme == "codex", url.host == "threads" {
            return url.path.lowercased() == "/" + threadID
        }
        for path in [url.path, url.fragment ?? ""] {
            let parts = path.split(whereSeparator: { "/?#".contains($0) })
            if let route = parts.firstIndex(where: { $0 == "local" || $0 == "threads" }) {
                return parts.dropFirst(route + 1).first?.lowercased() == threadID
            }
        }
        return !requireExplicit
    }

    struct Project: Sendable {
        let id: String
        let name: String
        let paths: [String]
    }
    var assignments = [String: String]()
    var byID = [String: Project]()
    var roots = [String: String]()

    mutating func add(_ project: Project) {
        byID[project.id] = project
        for path in project.paths where path.hasPrefix("/") && path != "/" {
            roots[Self.normalized(path)] = project.id
        }
    }

    init() {}
    init(home: URL) {
        let db = DesktopIndex(home: home)
        var settings: [String: [String: Any]] = [:]
        for row in db.rows(DesktopIndex.settings, """
            SELECT key,value FROM settings WHERE scope='global' AND key IN
            ('local-projects','thread-project-assignments','app-server-project-id-by-legacy-project-id-by-host',
             'thread-project-membership-host-ids')
            """) {
            settings[row[0]] = (try? JSONSerialization.jsonObject(with: Data(row[1].utf8))) as? [String: Any]
        }
        for row in db.rows("state_5.sqlite", """
            SELECT p.id,p.name,r.path FROM projects p LEFT JOIN project_roots r ON r.project_id=p.id
            ORDER BY p.position,r.position
            """) {
            let paths = (byID[row[0]]?.paths ?? []) + (row[2].isEmpty ? [] : [row[2]])
            add(Project(id: row[0], name: row[1], paths: paths))
        }
        let aliases = settings["app-server-project-id-by-legacy-project-id-by-host"]?["local"] as? [String: String] ?? [:]
        for (legacy, entry) in settings["local-projects"] ?? [:] {
            guard let p = entry as? [String: Any], let name = p["name"] as? String else { continue }
            let project = Project(id: aliases[legacy] ?? legacy, name: name, paths: p["rootPaths"] as? [String] ?? [])
            add(project)
            byID[legacy] = project
        }
        for (thread, entry) in settings["thread-project-assignments"] ?? [:] {
            if let host = settings["thread-project-membership-host-ids"]?[thread] as? String, host != "local" { continue }
            if entry is NSNull { assignments[thread] = ""; continue }
            guard let value = entry as? [String: Any] else { continue }
            if let id = value["projectId"] as? String {
                assignments[thread] = aliases[id] ?? id
            } else if value["projectId"] is NSNull || ["none", "unassigned"].contains(value["projectKind"] as? String ?? "") {
                assignments[thread] = ""
            }
        }
    }

    func project(_ thread: String, id: String?, directory: String) -> Project? {
        if let assignment = assignments[thread] {
            if assignment.isEmpty { return nil }
            if let exact = byID[assignment] { return exact }
        }
        if let id, let exact = byID[id] { return exact }
        guard directory.hasPrefix("/") else { return nil }
        var path = Self.normalized(directory)
        while path.count > 1 {
            if let root = roots[path] { return byID[root] }
            path = (path as NSString).deletingLastPathComponent
        }
        return nil
    }
}

struct RemoteTaskClock: Sendable {
    let id: String?
    let start: Double?
    let duration: Int?

    static func seconds(_ raw: Any?) -> Double? {
        if let n = (raw as? NSNumber)?.doubleValue, n > 0 {
            return n > 10_000_000_000 ? n / 1000 : n
        }
        guard let s = raw as? String else { return nil }
        let date = (try? Date(s, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true))) ?? (try? Date(s, strategy: .iso8601))
        return date?.timeIntervalSince1970
    }

    init(_ turn: [String: Any], prior: RemoteTaskClock? = nil, fallback: Double? = nil) {
        id = turn["id"] as? String
        start = Self.seconds(turn["startedAt"]) ?? (prior?.id == id ? prior?.start : nil) ?? fallback
        duration = (turn["durationMs"] as? Int).flatMap { $0 >= 0 ? $0 : nil }
            ?? Self.elapsed(start, Self.seconds(turn["completedAt"]))
    }
    static func elapsed(_ start: Double?, _ end: Double?) -> Int? {
        guard let start, let end, end >= start, end - start < 1e10 else { return nil }
        return Int(((end - start) * 1000).rounded())
    }
}

struct DesktopTimeline: Sendable {
    typealias Object = [String: Any]
    var turn: String?
    var state: String?
    private(set) var model: String?
    private(set) var depth: String?
    private(set) var fast: Bool?
    var startedAt: Double?
    var durationMs: Int?
    var open = false
    private(set) var modelBusy = false
    var revision: UInt64 = 0
    private var rows: [(String, Data)] = []
    private(set) var questions = Set<String>()

    var items: [Object] {
        rows.compactMap { (try? JSONSerialization.jsonObject(with: $0.1)) as? Object }
    }

    mutating func consume(_ line: Data, end: UInt64) {
        guard line.range(of: Data("\"event_msg\"".utf8)) != nil || line.range(of: Data("\"turn_context\"".utf8)) != nil,
              let record = (try? JSONSerialization.jsonObject(with: line)) as? Object,
              let event = record["payload"] as? Object else { return }
        if record["type"] as? String == "turn_context" {
            let settings = (event["collaboration_mode"] as? Object)?["settings"] as? Object
            model = event["model"] as? String ?? settings?["model"] as? String
            depth = event["effort"] as? String ?? event["reasoning_effort"] as? String ?? settings?["reasoning_effort"] as? String
            switch event["service_tier_for_turn"] as? String ?? event["service_tier"] as? String {
            case "fast", "priority": fast = true
            case "default", "standard": fast = false
            default: fast = nil
            }
            revision = end
            return
        }
        guard record["type"] as? String == "event_msg", let type = event["type"] as? String else { return }
        let tid = event["turn_id"] as? String
        switch type {
        case "task_started":
            modelBusy = false
            turn = tid
            startedAt = RemoteTaskClock.seconds(event["started_at"]) ?? RemoteTaskClock.seconds(record["timestamp"])
            durationMs = nil
            open = true
            state = "running"
            questions.removeAll()
        case "turn_aborted", "task_complete":
            if let turn, let tid, turn != tid { return }
            modelBusy = false
            turn = tid ?? turn
            startedAt = RemoteTaskClock.seconds(event["started_at"]) ?? startedAt
            durationMs = event["duration_ms"] as? Int ?? RemoteTaskClock.elapsed(startedAt,
                RemoteTaskClock.seconds(event["completed_at"]) ?? RemoteTaskClock.seconds(record["timestamp"]))
            open = false
            questions.removeAll()
            state = type == "turn_aborted" ? "paused" : event["error"] is Object ? "failed" : "idle"
        case "stream_error" where open:
            guard tid == nil || turn == tid else { return }
            modelBusy = RemoteCodexContent.atCapacity(event["error"] as? Object ?? event)
            state = "reconnecting"
        case "item_completed":
            guard let item = event["item"] as? Object, let kind = item["type"] as? String,
                  let id = item["id"] as? String else { return }
            if let tid, turn != tid {
                turn = tid
                startedAt = nil
                durationMs = nil
                open = true
                questions.removeAll()
            }
            if open {
                modelBusy = false
                state = kind == "Reasoning" ? "thinking" : "running"
            }
            var row: Object = ["id": id]
            switch kind {
            case "UserMessage":
                let content = item["content"] as? [Object] ?? []
                row["type"] = "userMessage"
                row["desktopTurn"] = tid ?? turn
                row["clientId"] = item["client_id"] as? String ?? item["clientId"] as? String
                row["content"] = content
                if let replies = RemoteCodexContent.questionReplies(row) {
                    for reply in replies { questions.remove(reply.call) }
                } else { questions.removeAll() }
            case "AgentMessage":
                let parts = (item["content"] as? [Object] ?? []).compactMap { $0["text"] as? String }
                row["type"] = "agentMessage"
                row["text"] = parts.joined(separator: "\n")
                if let list = item["questions"] as? [Object], !list.isEmpty {
                    row["questions"] = list
                    if open, item["delivery"] as? String == "async" { questions.insert(id) }
                }
            case "CommandExecution":
                row["type"] = "commandExecution"
                let command = (item["command"] as? [String])?.joined(separator: " ") ?? item["command"] as? String
                row["command"] = RemoteCodexContent.clip(command, 4096)
                row["aggregatedOutput"] = RemoteCodexContent.clip(item["aggregated_output"], 128_000)
                let actions = item["parsed_cmd"] as? [Object] ?? item["command_actions"] as? [Object]
                row["commandActions"] = actions?.map { action -> Object in
                    var entry: Object = [:]
                    entry["type"] = (action["type"] as? String)?.lowercased()
                    entry["path"] = action["path"] as? String ?? action["name"] as? String
                    return entry
                }
            case "FileChange":
                row["type"] = "fileChange"
                if let changes = item["changes"] as? [String: Object] {
                    row["changes"] = changes.keys.sorted().map { path -> Object in
                        let change = changes[path]
                        return ["path": path, "diff": RemoteCodexContent.clip(change?["unified_diff"] ?? change?["content"], 128_000)]
                    }
                } else {
                    row["changes"] = item["changes"]
                }
            case "ImageView":
                row["type"] = "imageView"
                row["path"] = item["path"] as? String
            case "ImageGeneration", "Extension":
                guard kind == "ImageGeneration" || item["kind"] as? String == "image_gen.generation" else { return }
                row["type"] = "imageGeneration"
                row["archived"] = (item["result"] as? String)?.isEmpty == false
            case "McpToolCall", "CollabAgentToolCall", "SubAgentActivity", "ContextCompaction":
                row["type"] = kind.prefix(1).lowercased() + kind.dropFirst()
                for key in ["tool","server","kind"] { row[key] = item[key] as? String }
            case "Reasoning": revision = end; return
            default: return
            }
            if let status = item["status"] as? String { row["status"] = status.lowercased() }
            guard let data = try? JSONSerialization.data(withJSONObject: row), data.count <= 12_000_000 else { return }
            rows.removeAll { $0.0 == id }
            rows.append((id, data))
            while rows.count > 100 || rows.reduce(0, { $0 + $1.1.count }) > 12_000_000 { rows.removeFirst() }
        default: return
        }
        revision = end
    }
}

extension RemoteCodexContent {
    // The desktop log can complete several parallel calls between two service rows.
    static func mergingDesktop(_ tail: [Object], into service: [Object]) -> [Object] {
        let keys = Set(service.compactMap { $0["id"] as? String })
        guard let first = tail.firstIndex(where: { keys.contains($0["id"] as? String ?? "") }) else {
            return service + tail
        }
        var merged = [Object]()
        var cursor = first
        for row in service {
            let id = row["id"] as? String
            if let anchor = tail[cursor...].firstIndex(where: { ($0["id"] as? String) == id }) {
                for missing in tail[cursor..<anchor] where !keys.contains(missing["id"] as? String ?? "") {
                    merged.append(missing)
                }
                cursor = anchor + 1
                if row["type"] as? String == "imageGeneration", tail[anchor]["archived"] as? Bool == true {
                    merged.append(tail[anchor])
                    continue
                }
            }
            merged.append(row)
        }
        merged.append(contentsOf: tail[cursor...].filter { !keys.contains($0["id"] as? String ?? "") })
        return merged
    }
}

actor DesktopMonitor {
    private struct Reader {
        var file: URL
        var offset: UInt64 = 0
        var inode: UInt64 = 0
        var modified = Date.distantPast
        var timeline = DesktopTimeline()
        var skipLine = false

        mutating func update() throws {
            let attrs = try FileManager.default.attributesOfItem(atPath: file.path)
            guard let size = attrs[.size] as? UInt64, let node = attrs[.systemFileNumber] as? UInt64,
                  let date = attrs[.modificationDate] as? Date, attrs[.type] as? FileAttributeType == .typeRegular else { throw RemoteCodexError.disconnected }
            if inode == node && offset == size && modified == date { return }
            let window: UInt64 = 12 << 20
            if inode != node || offset >= size || size - offset > 32 << 20 {
                timeline = DesktopTimeline()
                offset = size > window ? size - window : 0
                skipLine = offset != 0
            }
            inode = node
            modified = date
            let fd = open(file.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
            guard fd >= 0 else { throw RemoteCodexError.disconnected }
            let f = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            defer { try? f.close() }
            try f.seek(toOffset: offset)
            let base = offset
            let data = try f.read(upToCount: Int(size - base)) ?? Data()
            var start = data.startIndex
            while let end = data[start...].firstIndex(of: 10) {
                offset = base + UInt64(end + 1)
                if !skipLine { timeline.consume(data[start..<end], end: offset) }
                skipLine = false
                start = end + 1
            }
        }
    }

    private var checkedAt = Date.distantPast
    private var pause: String?
    func pauseReason(fresh: Bool = false) -> String? {
        if fresh || checkedAt.timeIntervalSinceNow < -2 {
            pause = DesktopIndex(home: home).pauseReason()
            checkedAt = Date()
        }
        return pause
    }

    private var readers: [String: Reader] = [:]
    private let home: URL

    init(home: URL) { self.home = home }

    func timeline(_ id: String) -> DesktopTimeline? {
        if readers[id] == nil {
            guard let file = DesktopIndex(home: home).file(id) else { return nil }
            readers[id] = Reader(file: file)
        }
        do { try readers[id]?.update() } catch { readers[id] = nil }
        guard var timeline = readers[id]?.timeline else { return nil }
        if let latest = DesktopIndex(home: home).latest(id), timeline.turn == nil || timeline.turn == latest[0] {
            timeline.startedAt = timeline.startedAt ?? Double(latest[2])
            let missing = timeline.turn == nil
            timeline.turn = latest[0]
            if missing || (timeline.open && latest[1] != "inProgress") {
                timeline.durationMs = Int(latest[3])
                timeline.open = latest[1] == "inProgress"
                switch latest[1] {
                case "completed": timeline.state = "idle"
                case "failed": timeline.state = "failed"
                case "interrupted": timeline.state = "paused"
                case "inProgress": timeline.state = "running"
                default: break
                }
            }
        }
        return timeline
    }

    func watch(_ ids: Set<String>) -> [String: DesktopTimeline] {
        readers = readers.filter { ids.contains($0.key) }
        var result = [String:DesktopTimeline]()
        for id in ids { result[id] = timeline(id) }
        return result
    }

    func projects() -> DesktopProjects { DesktopProjects(home: home) }
}

extension DesktopProjects {
    static func selected(home: URL) -> String? {
        guard let path = route(home: home), path.hasPrefix("/local/") else { return nil }
        return UUID(uuidString: String(path.dropFirst(7)))?.uuidString.lowercased()
    }

    static func route(home: URL) -> String? {
        let db = DesktopIndex(home: home)
        let query = "SELECT value FROM settings WHERE scope='global' AND key='electron-renderer-content-owner'"
        guard let value = db.rows(DesktopIndex.settings, query).first?.first,
              let owner = try? JSONDecoder().decode(String.self, from: Data(value.utf8)),
              let route = db.rows(DesktopIndex.settings,
                "SELECT value FROM settings WHERE scope=? AND key='desktop-last-route-v1'",
                "electron-owner-atoms:" + owner).first?.first,
              let json = try? JSONSerialization.jsonObject(with: Data(route.utf8), options: .fragmentsAllowed),
              let path = (json as? String) ?? (json as? [String: Any])?["route"] as? String,
              let url = URLComponents(string: path), url.host == nil, url.scheme == nil,
              url.query == nil || url.query == "hostId=local" else { return nil }
        return url.path
    }
}
