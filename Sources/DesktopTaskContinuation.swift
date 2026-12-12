import AppKit
import CryptoKit
import SQLite3

/// Identifies the open desktop conversation and its turn without storing the user's prompt.
struct DesktopTaskContinuation: Sendable {
    struct Pending: Sendable {
        let threadID: String
        let turnID: String
        let rollout: URL
        fileprivate let logEnd: UInt64
    }

    struct QuotaEventRevision: Equatable, Sendable {
        let threadID: String
        let file: URL
        let byteCount: Int
        let modified: Date
    }

    enum Activity { case working, finished, changed }

    enum Outcome {
        case noAction, opened, interrupted, running, unavailable

        var message: String {
            switch self {
            case .noAction: "已切换账号。"
            case .opened: "已切换账号，已返回原会话。"
            case .interrupted: "已返回原会话，原任务已中断。"
            case .running: "已返回原会话，原任务正在执行。"
            case .unavailable: "已切换账号，原会话未能打开。"
            }
        }
    }

    private let home: URL
    private let open: @MainActor @Sendable (URL, DesktopSwitchResult) async -> Bool

    init(home: URL? = nil,
         open: @escaping @MainActor @Sendable (URL, DesktopSwitchResult) async -> Bool = openInDesktop) {
        self.home = home ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex")
        self.open = open
    }

    private var desktopState: LocalTaskDatabase {
        LocalTaskDatabase(file: home.appendingPathComponent(".codex-global-state.sqlite"))
    }

    static func ownerKey(_ login: CodexAccountSnapshot) -> String? {
        guard let user = login.userID, !user.isEmpty, let account = login.accountID, !account.isEmpty,
              let data = try? JSONSerialization.data(withJSONObject: [user, account], options: .withoutEscapingSlashes) else { return nil }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func desktopOwner() -> String? {
        guard let value = desktopState.text("SELECT value FROM settings WHERE scope='global' AND key='electron-renderer-content-owner'") else { return nil }
        return try? JSONDecoder().decode(String.self, from: Data(value.utf8))
    }

    private func selectedThread(owner: String) -> String? {
        let sql = "SELECT value FROM settings WHERE scope=? AND key='desktop-last-route-v1'"
        guard let raw = desktopState.text(sql, "electron-owner-atoms:" + owner),
              let json = try? JSONSerialization.jsonObject(with: Data(raw.utf8), options: .fragmentsAllowed),
              let path = (json as? String) ?? (json as? [String: Any])?["route"] as? String,
              let route = URLComponents(string: path), route.scheme == nil, route.host == nil,
              route.fragment == nil, route.query == nil || route.query == "hostId=local",
              route.path.hasPrefix("/local/"), let id = UUID(uuidString: String(route.path.dropFirst(7))) else { return nil }
        return id.uuidString.lowercased()
    }

    private func rollout(for id: String) -> URL? {
        let db = LocalTaskDatabase(file: home.appendingPathComponent("state_5.sqlite"))
        let sql = """
            SELECT rollout_path FROM threads WHERE id=? AND archived=0
              AND originator='Codex Desktop' AND thread_source='user'
            """
        guard let path = db.text(sql, id) else { return nil }
        let file = URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL
        let root = home.appendingPathComponent("sessions").resolvingSymlinksInPath().standardizedFileURL
        guard file.path.hasPrefix(root.path + "/"), file.pathExtension == "jsonl",
              file.lastPathComponent.hasPrefix("rollout-"), file.lastPathComponent.contains(id) else { return nil }
        return file
    }

    private func selection(for login: CodexAccountSnapshot) -> (id: String, file: URL)? {
        guard let owner = Self.ownerKey(login), desktopOwner() == owner,
              let id = selectedThread(owner: owner), let file = rollout(for: id) else { return nil }
        return (id, file)
    }

    func selectedLocalThreadID(login: CodexAccountSnapshot) -> String? {
        selection(for: login)?.id
    }

    func quotaEventRevision(login: CodexAccountSnapshot) -> QuotaEventRevision? {
        guard let (id, file) = selection(for: login),
              let attributes = try? file.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
              let size = attributes.fileSize, let modified = attributes.contentModificationDate else { return nil }
        return QuotaEventRevision(threadID: id, file: file, byteCount: size, modified: modified)
    }

    private func waitForOwner(_ login: CodexAccountSnapshot) async -> Bool {
        guard let owner = Self.ownerKey(login) else { return false }
        let deadline = ContinuousClock.now + .seconds(12)
        while !Task.isCancelled {
            if desktopOwner() == owner { return true }
            guard ContinuousClock.now < deadline else { break }
            try? await Task.sleep(for: .milliseconds(200))
        }
        return false
    }

    func returnToLocalThread(_ id: String, login: CodexAccountSnapshot, desktop: DesktopSwitchResult) async -> Bool {
        guard desktop.wasRunning, UUID(uuidString: id)?.uuidString.lowercased() == id,
              let file = rollout(for: id), let location = URL(string: "codex://threads/" + id),
              await waitForOwner(login), await open(location, desktop) else { return false }
        let deadline = ContinuousClock.now + .seconds(5)
        while !Task.isCancelled, desktopOwner() == Self.ownerKey(login) {
            if let selected = selection(for: login), selected.id == id, selected.file == file { return true }
            guard ContinuousClock.now < deadline else { break }
            try? await Task.sleep(for: .milliseconds(120))
        }
        return false
    }

    func capture(login: CodexAccountSnapshot, process: DesktopProcess) async -> Pending? {
        guard let (id, file) = selection(for: login),
              let end = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              let event = TurnEvent.latest(in: file, until: UInt64(end)), event.foregroundStart, let turn = event.turn_id,
              let start = event.started_at, start >= Int(process.launched.timeIntervalSince1970) else { return nil }
        return Pending(threadID: id, turnID: turn, rollout: file, logEnd: UInt64(end))
    }

    func quotaInterruptedTask(login: CodexAccountSnapshot, process: DesktopProcess, now: Date = .now,
                             since: Date? = nil) async -> Pending? {
        guard let (id, file) = selection(for: login),
              let end = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              let failure = TurnEvent.latest(in: file, until: UInt64(end)),
              failure.type == "task_complete" || (failure.type == "turn_aborted" && failure.reason == "budget_limited"),
              failure.error?.code == "usage_limit_exceeded", let turn = failure.turn_id, UUID(uuidString: turn) != nil,
              failure.root_turn_id == nil || failure.root_turn_id == turn,
              let completion = failure.completed_at else { return nil }
        let finished = Date(timeIntervalSince1970: TimeInterval(completion))
        guard finished <= now, now.timeIntervalSince(finished) <= 300, since.map({ finished >= $0 }) ?? true,
              let start = TurnEvent.latest(in: file, until: UInt64(end), skippingLast: true, maximumBytes: .max),
              start.turn_id == turn, start.foregroundStart, let started = start.started_at,
              started >= Int(process.launched.timeIntervalSince1970), started <= completion else { return nil }
        return Pending(threadID: id, turnID: turn, rollout: file, logEnd: UInt64(end))
    }

    func canSwitchWhileIdle(login: CodexAccountSnapshot, process _: DesktopProcess) async -> Bool {
        guard let (_, file) = selection(for: login), let event = TurnEvent.latest(in: file) else { return false }
        return event.ended
    }

    func activity(of task: Pending, login: CodexAccountSnapshot) async -> Activity {
        guard let (id, file) = selection(for: login), id == task.threadID, file == task.rollout,
              let event = TurnEvent.latest(in: file), event.turn_id == task.turnID else { return .changed }
        return event.ended ? .finished : .working
    }

    func resume(_ task: Pending, login: CodexAccountSnapshot, desktop: DesktopSwitchResult,
                verifySelection: Bool = false) async -> Outcome {
        guard desktop.wasRunning, await waitForOwner(login), rollout(for: task.threadID) == task.rollout,
              let location = URL(string: "codex://threads/" + task.threadID) else { return .unavailable }
        guard let event = TurnEvent.latest(in: task.rollout), event.turn_id == task.turnID else { return .noAction }
        let opened = verifySelection
            ? await returnToLocalThread(task.threadID, login: login, desktop: desktop)
            : await open(location, desktop)
        guard opened else { return .unavailable }
        if let fresh = TurnEvent.latest(in: task.rollout, since: task.logEnd) {
            guard fresh.turn_id == task.turnID else { return .opened }
            if fresh.type == "task_started", let start = fresh.started_at,
               start >= Int(desktop.process.launched.timeIntervalSince1970) { return .running }
            if fresh.type == "task_complete" { return fresh.error == nil ? .opened : .interrupted }
        }
        return event.type == "task_complete" && event.error == nil ? .opened : .interrupted
    }

    @MainActor private static func openInDesktop(_ url: URL, _ desktop: DesktopSwitchResult) async -> Bool {
        guard (try? DesktopProcess.current(pid: desktop.process.pid)) == desktop.process else { return false }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        config.createsNewApplicationInstance = false
        config.promptsUserIfNeeded = false
        let opened = try? await NSWorkspace.shared.open([url], withApplicationAt: desktop.bundle, configuration: config)
        return opened?.processIdentifier == desktop.process.pid
    }
}

private struct LocalTaskDatabase {
    let file: URL

    func text(_ sql: String, _ parameter: String? = nil) -> String? {
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        guard sqlite3_open_v2(file.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { return nil }
        sqlite3_busy_timeout(db, 100)
        var query: OpaquePointer?
        defer { sqlite3_finalize(query) }
        guard sqlite3_prepare_v2(db, sql, -1, &query, nil) == SQLITE_OK else { return nil }
        if let parameter {
            let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            guard sqlite3_bind_text(query, 1, parameter, -1, transient) == SQLITE_OK else { return nil }
        }
        guard sqlite3_step(query) == SQLITE_ROW, let value = sqlite3_column_text(query, 0) else { return nil }
        return String(cString: value)
    }
}

private struct TurnEvent: Decodable {
    struct Attribution: Decodable { let turn_trigger: String? }
    struct TerminalError: Decodable {
        let code: String?
        enum CodingKeys: String, CodingKey { case codex_error_info }
        init(from decoder: Decoder) throws {
            let container = try? decoder.container(keyedBy: CodingKeys.self)
            code = try? container?.decode(String.self, forKey: .codex_error_info)
        }
    }
    struct Row: Decodable {
        let type: String
        let payload: TurnEvent
    }
    let type: String
    let turn_id: String?
    let reason: String?
    let root_turn_id: String?
    let started_at: Int?
    let completed_at: Int?
    let turn_attribution: Attribution?
    let error: TerminalError?

    var ended: Bool { type == "turn_aborted" || type == "task_complete" }
    var foregroundStart: Bool {
        type == "task_started" && (turn_attribution?.turn_trigger == nil || turn_attribution?.turn_trigger == "composer")
            && (root_turn_id == nil || root_turn_id == turn_id)
    }

    // The paginated history index can lag the active rollout. Scan backwards for lifecycle records.
    static func latest(in file: URL, since lowerOffset: UInt64 = 0, until upperOffset: UInt64 = .max,
                       skippingLast: Bool = false, maximumBytes: UInt64 = 16 * 1024 * 1024) -> TurnEvent? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        guard let end = try? handle.seekToEnd() else { return nil }
        var offset = min(upperOffset, end)
        let lowerBound = max(lowerOffset, offset - min(offset, maximumBytes))
        var remainder = Data()
        let decoder = JSONDecoder()
        var skip = skippingLast
        while offset > lowerBound, !Task.isCancelled {
            let size = min(offset - lowerBound, 128 * 1024)
            offset -= size
            guard (try? handle.seek(toOffset: offset)) != nil,
                  var data = try? handle.read(upToCount: Int(size)) else { return nil }
            data.append(remainder)
            let lines = data.split(separator: 10, omittingEmptySubsequences: false)
            for line in lines.dropFirst(offset == lowerOffset ? 0 : 1).reversed() {
                guard line.range(of: Self.eventMarker) != nil,
                      let event = try? decoder.decode(Row.self, from: line), event.type == "event_msg",
                      ["task_started", "turn_aborted", "task_complete"].contains(event.payload.type) else { continue }
                if skip { skip = false } else { return event.payload }
            }
            remainder = Data((lines.first ?? Data()).prefix(256 * 1024))
        }
        return nil
    }

    private static let eventMarker = Data("\"event_msg\"".utf8)
}
