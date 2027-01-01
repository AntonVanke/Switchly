import Foundation
import SQLite3

struct DesktopIndex {
    let home: URL

    func rows(_ file: String, _ sql: String, _ argument: String? = nil, _ second: String? = nil,
              _ third: String? = nil) -> [[String]] {
        let path = home.appendingPathComponent(file).path
        var db: OpaquePointer?
        defer { if let db { sqlite3_close(db) } }
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX | SQLITE_OPEN_NOFOLLOW, nil) == SQLITE_OK else { return [] }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(statement) }
        for (offset, value) in [argument, second, third].enumerated() {
            if let value {
                sqlite3_bind_text(statement, Int32(offset + 1), value, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
            }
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

    // A resumed conversation can keep its sidebar ID and use a separate history ID.
    static func historyID(_ thread: String, rollout: URL?) -> String {
        guard let name = rollout?.deletingPathExtension().lastPathComponent else { return thread }
        let suffix = String(name.suffix(36))
        return name.hasSuffix("-" + thread + "_" + suffix) && UUID(uuidString: suffix) != nil ? suffix : thread
    }

    func activeRollout(_ historyID: String) -> URL? {
        guard UUID(uuidString: historyID) != nil,
              let row = rows("state_5.sqlite", """
                SELECT id,rollout_path FROM threads WHERE \(Self.visible)
                AND (id=?1 OR substr(rollout_path,-43)='_'||?1||'.jsonl') LIMIT 1
                """, historyID).first,
              let url = file(row[0], path: row[1]) else { return nil }
        let name = url.deletingPathExtension().lastPathComponent
        if name.hasSuffix("-" + historyID) && row[0] == historyID { return url }
        return name.hasSuffix("-" + row[0] + "_" + historyID) ? url : nil
    }

    // A question may predate the recent log tail by many megabytes. Read only
    // question IDs and their replies for this turn, skipping tools and attachments.
    func activeQuestions(_ historyID: String) -> Set<String> {
        let events = rows(Self.history, """
            SELECT item_type,item_id,CASE WHEN item_type='userMessage' AND length(item_json)<262144
              AND instr(item_json,'send_user_message_question_reply')>0 THEN item_json ELSE '' END
            FROM thread_items WHERE thread_id=?1 AND turn_id=(
                SELECT turn_id FROM thread_turns WHERE thread_id=?1 ORDER BY rollout_ordinal DESC LIMIT 1)
              AND (item_type='userMessage' OR (item_type='agentMessage'
                AND json_extract(item_json,'$.delivery')='async' AND json_array_length(item_json,'$.questions')>0))
            ORDER BY rollout_ordinal
            """, historyID)
        var pending = Set<String>()
        for event in events {
            if event[0] == "agentMessage" { pending.insert(event[1]) }
            else if !event[2].isEmpty, let row = (try? JSONSerialization.jsonObject(with: Data(event[2].utf8))) as? [String: Any],
                    let replies = RemoteCodexContent.questionReplies(row) {
                pending.subtract(replies.map(\.call))
            } else { pending.removeAll() }
        }
        return pending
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
    private(set) var ordered = [Project]()
    var assignments = [String: String]()
    var byID = [String: Project]()
    private var roots = [String: Set<String>]()

    private mutating func add(id: String, name: String, paths: [String]) {
        guard !id.isEmpty, byID[id] == nil else { return }
        var seen = Set<String>()
        let paths = paths.filter { $0.hasPrefix("/") }.map(Self.normalized)
            .filter { $0 != "/" && seen.insert($0).inserted }
        // A migrated project may still be listed under its legacy ID without an explicit alias.
        if let first = paths.first, let ids = roots[first],
           let match = ids.compactMap({ byID[$0] }).first(where: { $0.name == name && Set($0.paths) == seen }) {
            byID[id] = match
            return
        }
        let project = Project(id: id, name: name, paths: paths)
        byID[id] = project
        ordered.append(project)
        for path in paths {
            roots[path, default: []].insert(id)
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
        let rows = db.rows("state_5.sqlite", """
            SELECT p.id,p.name,r.path FROM projects p LEFT JOIN project_roots r ON r.project_id=p.id
            ORDER BY p.position,p.id,r.position
            """)
        let grouped = Dictionary(grouping: rows) { $0[0] }
        for row in rows where byID[row[0]] == nil {
            add(id: row[0], name: row[1], paths: grouped[row[0]]?.map { $0[2] } ?? [])
        }
        let aliases = settings["app-server-project-id-by-legacy-project-id-by-host"]?["local"] as? [String: String] ?? [:]
        for (legacy, entry) in (settings["local-projects"] ?? [:]).sorted(by: { $0.key < $1.key }) {
            guard let p = entry as? [String: Any], let name = p["name"] as? String else { continue }
            add(id: aliases[legacy] ?? legacy, name: name, paths: p["rootPaths"] as? [String] ?? [])
        }
        for (legacy, id) in aliases where byID[legacy] == nil {
            byID[legacy] = byID[id]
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

    private func uniqueRoot(_ path: String) -> Project? {
        guard let ids = roots[path], ids.count == 1, let id = ids.first else { return nil }
        return byID[id]
    }

    var catalog: [[String:Any]] {
        let counts = Dictionary(grouping:ordered,by:\.name)
        return ordered.map { project in
            var row: [String:Any] = ["id":project.id, "name":project.name]
            row["cwd"] = project.paths.first
            if project.name.isEmpty || counts[project.name]?.count != 1 {
                row["issue"] = "请先在 Mac 上为项目设置唯一名称"
            }
            return row
        }
    }

    func proposedName(_ value: String) throws -> String {
        let name = value.trimmingCharacters(in:.whitespacesAndNewlines).precomposedStringWithCanonicalMapping
        let visible = name.unicodeScalars.filter { $0 != "\u{200c}" && $0 != "\u{200d}" }
        let invalid = CharacterSet.controlCharacters.union(.newlines).union(CharacterSet(charactersIn:"/\\:"))
        guard !visible.isEmpty, name.unicodeScalars.count <= 80, name.utf8.count <= 255, name != ".", name != "..",
              !visible.contains(where: invalid.contains)
        else { throw RemoteCodexError.detail("请填写有效的项目名称，不要输入文件路径") }
        guard !ordered.contains(where:{ $0.name.caseInsensitiveCompare(name) == .orderedSame }) else {
            throw RemoteCodexError.detail("已有同名项目，请直接选择或更换名称")
        }
        return name
    }

    func newChatProject(id:String?, directory:String?) -> Project? {
        guard let id, !id.isEmpty else { return directory.flatMap(newChatProject(at:)) }
        guard let project = byID[id], !project.name.isEmpty,
              !ordered.contains(where:{ $0.name == project.name && $0.id != project.id }) else { return nil }
        if let directory, !directory.isEmpty {
            guard directory.hasPrefix("/"), project.paths.contains(Self.normalized(directory)) else { return nil }
        }
        return project
    }

    func newChatProject(at directory: String) -> Project? {
        guard directory.hasPrefix("/"), let project = uniqueRoot(Self.normalized(directory)), !project.name.isEmpty,
              !byID.values.contains(where: { $0.name == project.name && $0.id != project.id }) else { return nil }
        return project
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
            if roots[path] != nil { return uniqueRoot(path) }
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
    private(set) var nativeResume = false
    var open = false
    private var retry: (issue: RemoteCodexContent.SubmissionIssue, expires: Date)?
    private(set) var failureMessage: String?
    var modelBusy: Bool { retry?.issue == .capacity && pauseReason != nil }
    var pauseReason: String? {
        guard open, state == "reconnecting", questions.isEmpty, let retry else { return nil }
        return retry.issue == .capacity ? "当前模型繁忙，Mac 正在重试" : retry.issue.message
    }
    var revision: UInt64 = 0
    private var rows: [(String, Data)] = []
    private(set) var questions = Set<String>()
    private(set) var approvals = Set<String>()

    var items: [Object] {
        rows.compactMap { (try? JSONSerialization.jsonObject(with: $0.1)) as? Object }
    }

    mutating func restoreActivity(turn: String, pending: Set<String>) {
        self.turn = turn
        nativeResume = false
        open = true
        state = "running"
        questions = pending
    }

    mutating func expireRetry(at now: Date = .now) {
        if let retry, retry.expires <= now { self.retry = nil }
    }

    mutating func reconcile(_ latest: [String]) {
        guard turn == nil || turn == latest[0] else { return }
        startedAt = startedAt ?? Double(latest[2])
        let missing = turn == nil
        turn = latest[0]
        if missing || (open && latest[1] != "inProgress") {
            durationMs = Int(latest[3])
            open = latest[1] == "inProgress"
            switch latest[1] {
            case "completed": state = "idle"
            case "failed": state = "failed"
            case "interrupted": state = "paused"
            case "inProgress": state = "running"
            default: break
            }
            if !open {
                retry = nil
                questions.removeAll()
                approvals.removeAll()
            }
        }
        if state == "failed" || state == "paused", failureMessage == nil, !latest[4].isEmpty,
           let error = try? JSONSerialization.jsonObject(with: Data(latest[4].utf8)) as? Object {
            failureMessage = RemoteCodexContent.failureMessage(error)
        }
    }

    mutating func consume(_ line: Data, end: UInt64, statusOnly: Bool = false, modified: Date = .now) {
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
            let trigger = (event["turn_attribution"] as? Object)?["turn_trigger"] as? String
            nativeResume = (trigger == "resume_interrupted_task" || trigger == "app_update_resume") &&
                (event["root_turn_id"] as? String ?? tid) == tid
            retry = nil
            failureMessage = nil
            turn = tid
            startedAt = RemoteTaskClock.seconds(event["started_at"]) ?? RemoteTaskClock.seconds(record["timestamp"])
            durationMs = nil
            open = true
            state = "running"
            questions.removeAll()
            approvals.removeAll()
        case "turn_aborted", "task_complete":
            if let turn, let tid, turn != tid { return }
            retry = nil
            failureMessage = (event["error"] as? Object).map(RemoteCodexContent.failureMessage)
            turn = tid ?? turn
            startedAt = RemoteTaskClock.seconds(event["started_at"]) ?? startedAt
            durationMs = event["duration_ms"] as? Int ?? RemoteTaskClock.elapsed(startedAt,
                RemoteTaskClock.seconds(event["completed_at"]) ?? RemoteTaskClock.seconds(record["timestamp"]))
            open = false
            questions.removeAll()
            approvals.removeAll()
            state = type == "turn_aborted" ? "paused" : event["error"] is Object ? "failed" : "idle"
        case "exec_approval_request", "apply_patch_approval_request", "request_permissions":
            guard open, tid == nil || tid == turn, let call = event["call_id"] as? String else { return }
            approvals.insert(call)
        case "exec_command_begin", "exec_command_end", "patch_apply_begin", "patch_apply_end", "permissions_response", "approval_response":
            guard let call = event["call_id"] as? String, approvals.remove(call) != nil else { return }
        case "stream_error" where open:
            guard let turn, tid == nil || turn == tid else { return }
            // Retry evidence belongs to this turn only. A silent or exited desktop must not lock it indefinitely.
            let timestamp = RemoteTaskClock.seconds(record["timestamp"]) ?? modified.timeIntervalSince1970
            let expires = Date(timeIntervalSince1970: min(timestamp, modified.timeIntervalSince1970) + 60)
            retry = RemoteCodexContent.submissionIssue(event["error"] as? Object ?? event).map { ($0, expires) }
            expireRetry()
            state = "reconnecting"
        case "item_started" where open && state == "reconnecting":
            guard tid == nil || turn == tid else { return }
            retry = nil
            state = "running"
        case "item_completed":
            guard let item = event["item"] as? Object, let kind = item["type"] as? String,
                  let id = item["id"] as? String else { return }
            if let tid, turn != tid {
                nativeResume = false
                turn = tid
                failureMessage = nil
                startedAt = nil
                durationMs = nil
                open = true
                questions.removeAll()
                approvals.removeAll()
            }
            if open {
                retry = nil
                state = kind == "Reasoning" ? "thinking" : "running"
            }
            approvals.remove(id)
            if statusOnly && kind != "UserMessage" && kind != "AgentMessage" { return }
            var row: Object = ["id": id]
            row["desktopTurn"] = tid ?? turn
            switch kind {
            case "UserMessage":
                let content = item["content"] as? [Object] ?? []
                row["type"] = "userMessage"
                row["desktopTime"] = RemoteTaskClock.seconds(record["timestamp"])
                row["clientId"] = item["client_id"] as? String ?? item["clientId"] as? String
                row["content"] = content
                if let replies = RemoteCodexContent.questionReplies(row) {
                    for reply in replies { questions.remove(reply.call) }
                } else { questions.removeAll() }
            case "AgentMessage":
                if !statusOnly {
                    let parts = (item["content"] as? [Object] ?? []).compactMap { $0["text"] as? String }
                    row["type"] = "agentMessage"
                    row["text"] = parts.joined(separator: "\n")
                }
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
            if statusOnly { return }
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

struct DesktopActivity: Equatable, Sendable {
    var waiting = 0
    var executing = 0
    var thinking = 0
    var reconnecting = 0
    var running: Int { executing + thinking + reconnecting }
    var total: Int { waiting + running }

    mutating func include(_ timeline: DesktopTimeline) {
        guard timeline.open else { return }
        if !timeline.questions.isEmpty { waiting += 1 }
        else if timeline.state == "reconnecting" { reconnecting += 1 }
        else if timeline.state == "thinking" { thinking += 1 }
        else { executing += 1 }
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

        mutating func update(activity: (index: DesktopIndex, id: String, turn: String)? = nil) throws {
            let attrs = try FileManager.default.attributesOfItem(atPath: file.path)
            guard let size = attrs[.size] as? UInt64, let node = attrs[.systemFileNumber] as? UInt64,
                  let date = attrs[.modificationDate] as? Date, attrs[.type] as? FileAttributeType == .typeRegular else { throw RemoteCodexError.disconnected }
            if inode == node && offset == size && modified == date { return }
            let window: UInt64 = activity == nil ? 12 << 20 : 512 << 10
            if inode != node || offset >= size || size - offset > 32 << 20 {
                timeline = DesktopTimeline()
                offset = size > window ? size - window : 0
                skipLine = offset != 0
                if skipLine, let activity {
                    timeline.restoreActivity(turn: activity.turn, pending: activity.index.activeQuestions(activity.id))
                }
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
                if !skipLine { timeline.consume(data[start..<end], end: offset, statusOnly: activity != nil, modified: date) }
                skipLine = false
                start = end + 1
            }
        }
    }

    private var readers: [String: Reader] = [:]
    private let home: URL

    private var activityReaders = [String: Reader]()

    init(home: URL) { self.home = home }

    // The status reader only follows foreground user threads with a live turn.
    // The database resolves completions even when the last rollout event hasn't arrived yet.
    func activity() -> DesktopActivity {
        let index = DesktopIndex(home: home)
        let candidates = index.rows(DesktopIndex.history, """
            SELECT thread_id,turn_id FROM thread_turns AS t
            WHERE status='inProgress' AND rollout_ordinal=(
                SELECT max(rollout_ordinal) FROM thread_turns WHERE thread_id=t.thread_id)
            """)
        var active = Set<String>()
        var summary = DesktopActivity()
        for candidate in candidates {
            guard !Task.isCancelled else { break }
            let id = candidate[0]
            guard let file = index.activeRollout(id), active.insert(id).inserted else { continue }
            if activityReaders[id]?.file != file { activityReaders[id] = Reader(file: file) }
            do { try activityReaders[id]?.update(activity: (index, id, candidate[1])) }
            catch { activityReaders[id] = nil }
            guard let timeline = activityReaders[id]?.timeline else { continue }
            if timeline.turn == nil { summary.executing += 1 }
            else if timeline.turn == candidate[1] { summary.include(timeline) }
        }
        activityReaders = activityReaders.filter { active.contains($0.key) }
        return summary
    }

    func clearActivity() { activityReaders.removeAll() }

    func timeline(_ id: String, refreshPath: Bool = true) -> DesktopTimeline? {
        // Resuming can replace the rollout while the old file still exists.
        if refreshPath || readers[id] == nil {
            guard let file = DesktopIndex(home: home).file(id) else {
                readers[id] = nil
                return nil
            }
            if readers[id]?.file != file { readers[id] = Reader(file: file) }
        }
        do { try readers[id]?.update() } catch { readers[id] = nil }
        guard let reader = readers[id] else { return nil }
        var timeline = reader.timeline
        timeline.expireRetry()
        let historyID = DesktopIndex.historyID(id, rollout: reader.file)
        if let latest = DesktopIndex(home: home).latest(historyID) { timeline.reconcile(latest) }
        return timeline
    }

    func watch(_ ids: Set<String>) -> [String: DesktopTimeline] {
        readers = readers.filter { ids.contains($0.key) }
        var result = [String:DesktopTimeline]()
        for id in ids { result[id] = timeline(id, refreshPath: false) }
        return result
    }

    func projects() -> DesktopProjects { DesktopProjects(home: home) }
}

extension DesktopProjects {
    static func selected(home: URL) -> String? {
        guard let path = route(home: home), path.hasPrefix("/local/") else { return nil }
        return UUID(uuidString: String(path.dropFirst(7)))?.uuidString.lowercased()
    }

    static func ownerScope(home: URL) -> String? {
        let db = DesktopIndex(home: home)
        let query = "SELECT value FROM settings WHERE scope='global' AND key='electron-renderer-content-owner'"
        guard let value = db.rows(DesktopIndex.settings, query).first?.first,
              let owner = try? JSONDecoder().decode(String.self, from: Data(value.utf8)), !owner.isEmpty else { return nil }
        return "electron-owner-atoms:" + owner
    }

    static func route(home: URL, homeComposer: Bool = false) -> String? {
        guard let scope = ownerScope(home: home),
              let row = DesktopIndex(home: home).rows(DesktopIndex.settings,
                "SELECT count(*),max(value) FROM settings WHERE scope=? AND key='desktop-last-route-v1'",
                scope).first else { return nil }
        // The desktop removes this setting on its home screen. Never treat an
        // unreadable database, an unknown owner or a malformed route as home.
        if row[0] == "0" && homeComposer { return "/" }
        guard row[0] == "1", let route = row.last,
              let json = try? JSONSerialization.jsonObject(with: Data(route.utf8), options: .fragmentsAllowed),
              let path = (json as? String) ?? (json as? [String: Any])?["route"] as? String,
              let url = URLComponents(string: path), url.host == nil, url.scheme == nil, url.fragment == nil,
              url.path.hasPrefix("/"),
              url.query == nil || url.query == "hostId=local" else { return nil }
        return url.path
    }
}
