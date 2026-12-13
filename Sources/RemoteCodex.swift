import Foundation

@MainActor
final class RemoteCodex {
    typealias Object = [String: Any]
    typealias Content = RemoteCodexContent

    struct Prompt {
        let id: Any
        let thread: String
        let turn: String
        let item: Object
    }

    let emit: @MainActor (Object) -> Void
    private let program: URL?
    private let home: URL
    lazy var resources = RemoteCodexResources(home: home)
    private var connection: RemoteCodexSession?
    private var startup: Task<RemoteCodexSession, Error>?
    private var generation = 0
    private let monitor: DesktopMonitor
    private var projects = DesktopProjects()
    private var serverProjects: [DesktopProjects.Project] = []
    private var catalogDate = Date.distantPast
    private var watching: Task<Void, Never>?
    private var observed = [String: DesktopTimeline]()
    private var watchlist = [String: Date]()
    private var eventSerial = [String: UInt64]()
    private var historyVersions = [String: String]()
    private var deltas = [String: [(revision: String, hashes: [String: Int])]]()
    private var firstPages = [String: (rows: [Object], cursor: String?)]()
    private var submitted = [String: String]()
    struct Card {
        let thread: String
        let call: String
        let turn: String?
        let questions: [Object]
        let fromService: Bool
    }
    var cards = [String: Card]()
    private let instance = UUID().uuidString
    private var workspaces: [String: String] = [:]
    private var seen: Set<String> = []
    private var tools: [String: String] = [:]
    private var models: [String: Object] = [:]
    private var sending: Set<String> = []
    private var queued = [String: [String]]()
    private var attached: Set<String> = []
    private var releasing = [String: Task<Void, Never>]()
    var completedTurns = [String: String]()
    var clocks = [String: RemoteTaskClock]()
    private var following = Set<String>()
    private var queueWorkers = [String: Task<Void, Never>]()
    private var configurations = [String: Object]()
    private var storedStatus: [String: (updated: Int, state: String)] = [:]
    private var nonProject: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Switchly/Chats", isDirectory: true)
    }
    private var uploads: URL { FileManager.default.temporaryDirectory.appendingPathComponent("SwitchlyAttachments") }
    var sharedDaemon = false
    var desktopAnswersEnabled = false
    var prompts: [String: Prompt] = [:]
    var liveState: [String: String] = [:]
    var turns: [String: String] = [:]
    var partials: [String: [String: String]] = [:]
    var lastDelta: [String: TimeInterval] = [:]
    var hasStandaloneWork: Bool {
        !sharedDaemon && (!sending.isEmpty || !turns.isEmpty || !prompts.isEmpty)
    }

    init(program: URL? = nil, home: URL? = nil, emit: @escaping @MainActor (Object) -> Void) {
        self.emit = emit
        self.program = program
        let folder = home ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex")
        self.home = folder
        monitor = DesktopMonitor(home: folder)
    }

    private func executable() throws -> URL {
        if let program { return program }
        for app in ["ChatGPT", "Codex"] {
            for dir in ["/Applications", NSHomeDirectory() + "/Applications"] {
                for path in ["codex-cli/CodexCLI.app/Contents/MacOS/codex", "codex-cli/bin/codex", "codex"] {
                    let url = URL(fileURLWithPath: "\(dir)/\(app).app/Contents/Resources/\(path)")
                    if FileManager.default.isExecutableFile(atPath: url.path) { return url }
                }
            }
        }
        throw RemoteCodexError.detail("请在 Mac 上安装 ChatGPT 或 Codex")
    }

    func stop() {
        generation += 1
        startup?.cancel()
        startup = nil
        connection?.close()
        connection = nil
        clear()
    }

    private func clear() {
        prompts.removeAll()
        turns.removeAll()
        liveState.removeAll()
        partials.removeAll()
        resources.clear()
        lastDelta.removeAll()
        watching?.cancel()
        watching = nil
        observed.removeAll()
        watchlist.removeAll()
        eventSerial.removeAll()
        historyVersions.removeAll()
        deltas.removeAll()
        firstPages.removeAll()
        cards.removeAll()
        submitted.removeAll()
        projects = DesktopProjects()
        serverProjects.removeAll()
        catalogDate = .distantPast
        workspaces.removeAll()
        seen.removeAll()
        attached.removeAll()
        for task in releasing.values { task.cancel() }
        releasing.removeAll()
        completedTurns.removeAll()
        clocks.removeAll()
        queueWorkers.values.forEach { $0.cancel() }
        queueWorkers.removeAll()
        following.removeAll()
        configurations.removeAll()
        storedStatus.removeAll()
        tools.removeAll()
        models.removeAll()
    }

    private func connect() async throws -> RemoteCodexSession {
        if let startup { return try await startup.value }
        if let connection, connection.connected { return connection }
        let epoch = generation
        let startup = Task { try await self.launch() }
        self.startup = startup
        defer { if epoch == generation { self.startup = nil } }
        return try await startup.value
    }

    private func launch() async throws -> RemoteCodexSession {
        let program = try executable()
        for shared in [true, false] {
            try Task.checkCancellation()
            let session = try RemoteCodexSession(
                program: program,
                arguments: shared ? ["app-server", "proxy"] : ["app-server", "--listen", "stdio://"],
                directory: home
            )
            sharedDaemon = shared
            connection = session
            session.onMessage = { [weak self, weak session] message in
                if let self, let session, self.connection === session { self.receive(message, session: session) }
            }
            session.onDisconnect = { [weak self, weak session] in
                if let self, self.connection === session {
                    self.connection = nil
                    self.clear()
                }
            }
            do {
                try await session.initialize(timeout: .seconds(shared ? 4 : 14))
                try Task.checkCancellation()
                return session
            } catch {
                session.close()
                if !shared { throw error }
            }
        }
        throw RemoteCodexError.disconnected
    }

    func handle(_ request: Object) async throws -> Object {
        let params = request["params"] as? Object ?? [:]
        if request["method"] as? String == "resource" { return try await resources.fetch(params) }
        let session = try await connect()
        switch request["method"] as? String {
        case "threads": return try await list(session, params)
        case "thread": return try await history(session, params)
        case "options": return try await options(session)
        case "send":
            do { return try await send(session, params) }
            catch RemoteCodexError.occupied where params["queueSupported"] as? Bool == true {
                if params["mode"] as? String == "follow" {
                    return try await enqueue(session, params)
                }
                return ["occupied": true]
            }
        case "enqueue": return try await enqueue(session, params)
        case "queued": return try await queuedAction(session, params)
        case "answer":
            if let key = params["requestId"] as? String, cards[key] != nil {
                return try await answerDesktop(session, params, key: key)
            }
            return try await answer(session, params)
        case "stop":
            let thread = try validatedID(params)
            guard let turn = turns[thread], (params["turnId"] as? String ?? turn) == turn else {
                throw RemoteCodexError.detail("原任务已结束或在其他窗口运行")
            }
            _ = try await session.call("turn/interrupt", ["threadId": thread, "turnId": turn])
            return [:]
        default: throw RemoteCodexError.detail("不支持该操作")
        }
    }

    private func validatedID(_ params: Object) throws -> String {
        guard let id = params["threadId"] as? String, seen.contains(id) || UUID(uuidString: id) != nil else {
            throw RemoteCodexError.detail("请重新选择对话")
        }
        return id
    }

    func changed(_ id: String) {
        eventSerial[id, default: 0] &+= 1
        historyVersions[id] = nil
        firstPages[id] = nil
    }

    private func follow(_ ids: [String]) async {
        for id in ids { watchlist[id] = Date() }
        if watching == nil {
            watching = Task { [weak self] in
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .milliseconds(700)) } catch { break }
                    await self?.tick()
                }
            }
        }
        for id in ids where observed[id] == nil {
            observed[id] = await monitor.timeline(id)
        }
    }

    private func tick() async {
        watchlist = watchlist.filter { $0.value.timeIntervalSinceNow > -60 }
        let snapshots = await monitor.watch(Set(watchlist.keys))
        guard !Task.isCancelled else { return }
        let before = observed
        observed = snapshots
        for (id, fresh) in snapshots where before[id]?.revision != fresh.revision {
            historyVersions[id] = nil
            cards = cards.filter { $0.value.thread != id || $0.value.fromService || fresh.questions.contains($0.value.call) }
            if prompts.values.contains(where: { $0.thread == id }) { continue }
            let status = desktopState(id) ?? liveState[id] ?? "idle"
            var change: Object = ["event": "thread", "threadId": id, "state": status, "refresh": true]
            change["turnId"] = turns[id]
            addClock(to: &change, thread: id)
            emit(change)
        }
        for id in before.keys where snapshots[id] == nil {
            firstPages[id] = nil
            historyVersions[id] = nil
            deltas[id] = nil
            cards = cards.filter { $0.value.thread != id }
        }
    }

    private func desktopState(_ id: String) -> String? {
        guard let snapshot = observed[id] else { return nil }
        if snapshot.questions.contains(where: { submitted[id + "/" + $0] == nil }) { return "waiting" }
        return snapshot.state
    }

    private func list(_ session: RemoteCodexSession, _ params: Object) async throws -> Object {
        var args: Object = ["limit": 60, "sortKey": "updated_at", "archived": false, "useStateDbOnly": true]
        if let cursor = params["cursor"] as? String { args["cursor"] = cursor }
        if args["cursor"] == nil {
            projects = await monitor.projects()
            if catalogDate.timeIntervalSinceNow < -30,
               let response = try? await session.call("project/list", ["limit": 100], timeout: .seconds(2)) {
                catalogDate = Date()
                serverProjects = (response["data"] as? [Object] ?? []).compactMap { project in
                    guard let id = project["id"] as? String, let name = project["name"] as? String else { return nil }
                    let roots = (project["roots"] as? [Object] ?? []).compactMap { $0["path"] as? String }
                    return .init(id: id, name: name, paths: roots)
                }
            }
            for project in serverProjects { projects.add(project) }
        }
        let result = try await session.call("thread/list", args)
        let threads = result["data"] as? [Object] ?? []
        let recent = threads.filter { Date().timeIntervalSince1970 - ($0["updatedAt"] as? Double ?? 0) < 86400 }
        await follow(recent.compactMap { $0["id"] as? String })
        let rows: [Object] = threads.compactMap { thread in
            guard let id = thread["id"] as? String else { return nil }
            seen.insert(id)
            let dir = thread["cwd"] as? String ?? ""
            let project = projects.project(id, id: thread["projectId"] as? String, directory: dir)
            let preview = Content.clip(Content.messageText(thread["preview"] as? String ?? "").body, 150)
            let title = Content.clip(Content.messageText(thread["name"] as? String ?? "").body, 160)
            var row: Object = [
                "id": id, "title": title.isEmpty ? (preview.isEmpty ? "新对话" : preview) : title,
                "project": project?.name ?? "", "state": state(for: thread),
                "snippet": preview, "updatedAt": thread["updatedAt"] as? Int ?? 0
            ]
            addClock(to: &row, thread: id)
            if let project, !dir.isEmpty {
                workspaces[dir] = serverProjects.contains(where: { $0.id == project.id }) ? project.id : ""
                row["cwd"] = dir
            }
            return row
        }
        var page: Object = ["threads": rows]
        page["cursor"] = result["nextCursor"] as? String
        if args["cursor"] == nil {
            let revision = String(try JSONSerialization.data(withJSONObject: page, options: .sortedKeys).hashValue)
            if params["revision"] as? String == revision { return ["revision": revision, "unchanged": true] }
            page["revision"] = revision
        }
        return page
    }

    func addClock(to message: inout Object, thread id: String) {
        let desktop = observed[id]
        let expected = turns[id] ?? desktop?.turn
        let service = clocks[id].flatMap { expected == nil || $0.id == expected ? $0 : nil }
        let useDesktop = desktop?.turn == expected
        message["startedAt"] = (useDesktop ? desktop?.startedAt : nil) ?? service?.start
        if turns[id] == nil {
            message["durationMs"] = (useDesktop ? desktop?.durationMs : nil) ?? service?.duration
        }
    }

    private func state(for thread: Object, latest: Object? = nil) -> String {
        let id = thread["id"] as? String ?? ""
        if prompts.values.contains(where: { $0.thread == id }) { return "waiting" }
        if cards.values.contains(where: { $0.thread == id && $0.fromService }) { return "waiting" }
        if turns[id] == nil, let status = desktopState(id) { return status }
        if (thread["status"] as? Object)?["type"] as? String == "notLoaded" {
            if let latest, let updated = thread["updatedAt"] as? Int {
                storedStatus[id] = (updated, Content.state(thread, latestTurn: latest))
            }
            if let snapshot = storedStatus[id], snapshot.updated == thread["updatedAt"] as? Int { return snapshot.state }
        }
        return liveState[id] ?? Content.state(thread, latestTurn: latest)
    }

    private func subscription(_ args: Object) -> Object {
        guard !sharedDaemon else { return args }
        var local = args
        local["config"] = ["thread_unload_delay_secs": 0]
        return local
    }

    private func attach(_ session: RemoteCodexSession, _ id: String) async throws {
        if let task = releasing[id] { await task.value }
        guard session === connection else { throw RemoteCodexError.disconnected }
        guard !attached.contains(id) else { return }
        let args = subscription(["threadId": id, "excludeTurns": true])
        let response: Object
        do { response = try await session.call("thread/resume", args) }
        catch RemoteCodexError.occupied where sending.contains(id) {
            try await Task.sleep(for: .milliseconds(350))
            guard connection === session else { throw RemoteCodexError.disconnected }
            response = try await session.call("thread/resume", args)
        }
        guard (response["thread"] as? Object)?["id"] as? String == id else {
            throw RemoteCodexError.detail("无法连接原会话")
        }
        attached.insert(id)
    }

    func detach(_ id: String) { attached.remove(id) }

    func releaseIfIdle(_ id: String) {
        guard !sharedDaemon, let session = connection, attached.contains(id), releasing[id] == nil,
              !sending.contains(id), turns[id] == nil,
              !prompts.values.contains(where: { $0.thread == id }) else { return }
        // Leave other devices and other running threads on the same connection.
        releasing[id] = Task { [weak self, weak session] in
            guard let self, let session, session === self.connection, !Task.isCancelled else { return }
            defer { if session === self.connection { self.releasing[id] = nil } }
            guard self.turns[id] == nil else { return }
            do {
                let result = try await session.call("thread/unsubscribe", ["threadId": id], timeout: .seconds(4))
                guard session === self.connection else { return }
                if result["status"] as? String == "unsubscribed" {
                    for _ in 0..<30 where self.attached.contains(id) {
                        try await Task.sleep(for: .milliseconds(30))
                    }
                }
                self.detach(id)
            } catch {
                guard session === self.connection, !Task.isCancelled else { return }
                self.detach(id)
                if !self.hasStandaloneWork && self.releasing.count == 1 && self.attached.isEmpty {
                    session.close()
                }
            }
        }
    }

    private func startTurn(_ session: RemoteCodexSession, id: String, args: Object, queued: Bool = false) async throws -> String {
        let response = try await session.call(queued ? "thread/queue/start" : "turn/start", args)
        guard session === connection, let turn = (response["turn"] as? Object)?["id"] as? String else {
            throw RemoteCodexError.detail("请刷新对话，核对任务是否已开始")
        }
        if completedTurns[id] != turn {
            turns[id] = turn
            if let raw = response["turn"] as? Object {
                clocks[id] = RemoteTaskClock(raw, prior: clocks[id], fallback: Date().timeIntervalSince1970)
            }
            liveState[id] = "running"
        }
        return turn
    }

    private func latestTurn(_ session: RemoteCodexSession, _ id: String, timeout: Duration = .seconds(22)) async throws -> Object? {
        let result = try await session.call("thread/turns/list", [
            "threadId": id, "limit": 1, "sortDirection": "desc", "itemsView": "notLoaded"
        ], timeout: timeout)
        return (result["data"] as? [Object])?.first
    }

    private func history(_ session: RemoteCodexSession, _ params: Object) async throws -> Object {
        let id = try validatedID(params)
        let first = params["cursor"] == nil
        if first, queued[id] != nil { _ = try? await pendingQueue(session, id) }
        if first { await follow([id]) }
        let timeline = first ? await monitor.timeline(id) : nil
        var serviceCalls: [String: String] = [:]
        if let timeline { observed[id] = timeline }
        let stamp = "\(instance)-\(timeline?.revision ?? 0)-\(eventSerial[id] ?? 0)"
        if first, timeline != nil, params["revision"] as? String == stamp, historyVersions[id] == stamp {
            return ["unchanged": true, "revision": stamp]
        }
        var page: Object = [:]
        var latest: Object?
        var thread: Object = ["id": id]
        var raw: [Object] = []
        if let cached = firstPages[id], first, timeline != nil, turns[id] == nil {
            raw = cached.rows
            page["cursor"] = cached.cursor
        } else {
            let response = try await session.call("thread/read", ["threadId": id, "includeTurns": false])
            guard let value = response["thread"] as? Object, value["id"] as? String == id else {
                throw RemoteCodexError.detail("对话已不可用")
            }
            thread = value
            if first {
                var options = configurations[id] ?? [:]
                if let model = value["model"] as? String { options["model"] = model }
                if let depth = value["reasoningEffort"] as? String { options["depth"] = depth }
                configurations[id] = options
            }
            if sharedDaemon, (thread["status"] as? Object)?["type"] as? String == "active" {
                try? await attach(session, id)
            }
            do {
                var args: Object = ["threadId": id, "limit": 100, "sortDirection": "desc"]
                args["cursor"] = params["cursor"] as? String
                if timeline == nil || attached.contains(id) { latest = try await latestTurn(session, id) }
                else if first, timeline?.startedAt == nil, clocks[id]?.id != timeline?.turn || clocks[id] == nil {
                    latest = try? await latestTurn(session, id, timeout: .seconds(4))
                }
                let result = try await session.call("thread/items/list", args)
                raw = (result["data"] as? [Object] ?? []).reversed().compactMap { entry in
                    guard let row = entry["item"] as? Object else { return nil }
                    if let call = row["id"] as? String, row["delivery"] as? String == "async",
                       let turn = entry["turnId"] as? String, turn == latest?["id"] as? String {
                        serviceCalls[call] = turn
                    }
                    return row
                }
                page["cursor"] = result["nextCursor"] as? String
            } catch RemoteCodexError.rpc where first {
                let response = try await session.call("thread/read", ["threadId": id, "includeTurns": true])
                let turns = (response["thread"] as? Object)?["turns"] as? [Object] ?? []
                latest = turns.last
                raw = turns.suffix(25).flatMap { $0["items"] as? [Object] ?? [] }
            }
            if let project = projects.project(id, id: thread["projectId"] as? String, directory: thread["cwd"] as? String ?? "") {
                page["project"] = project.name
            }
        }
        if let timeline {
            let tail = timeline.items
            let known = Set(raw.compactMap { $0["id"] as? String })
            let start = tail.lastIndex { known.contains($0["id"] as? String ?? "") }.map { $0 + 1 } ?? 0
            raw.append(contentsOf: tail.dropFirst(start))
            if firstPages.count >= 6 { firstPages.removeAll() }
            if raw.count < 180 && !raw.contains(where: { $0["type"] as? String == "imageGeneration" }) {
                firstPages[id] = (raw, page["cursor"] as? String)
            } else { firstPages[id] = nil }
        }
        if first, let latest, turns[id] == nil || latest["id"] as? String == turns[id] {
            clocks[id] = RemoteTaskClock(latest, prior: clocks[id])
        }
        var current = state(for: thread, latest: latest)
        if attached.contains(id), releasing[id] == nil, latest?["status"] as? String == "inProgress",
           let turn = latest?["id"] as? String, completedTurns[id] != turn, turns[id] == nil { turns[id] = turn }
        var items = Content.transcript(raw, thread: id, resources: resources)
        if first {
            for index in items.indices where items[index]["kind"] as? String == "question" {
                guard let call = items[index]["id"] as? String, let questions = items[index]["questions"] as? [Object],
                      items[index]["answered"] == nil else { continue }
                if let response = submitted[id + "/" + call] {
                    items[index]["answered"] = response
                } else if timeline?.questions.contains(call) == true || (timeline == nil && serviceCalls[call] != nil)
                            || cards[id + "/" + call]?.fromService == true {
                    let key = id + "/" + call
                    let fromService = timeline == nil || turns[id] != nil
                    cards[key] = Card(thread: id, call: call, turn: serviceCalls[call] ?? timeline?.turn ?? cards[key]?.turn,
                                      questions: questions, fromService: fromService)
                    items[index]["requestId"] = key
                    current = "waiting"
                }
            }
            let activeKeys = Set(items.compactMap { $0["requestId"] as? String })
            cards = cards.filter { $0.value.thread != id || activeKeys.contains($0.key) }
            if timeline != nil {
                historyVersions[id] = stamp
                page["revision"] = stamp
            }
        }
        if params["cursor"] == nil {
            if let error = latest?["error"] as? Object {
                items.append(["id": "failure-\(latest?["id"] as? String ?? id)", "kind": "error",
                              "text": Content.clip(error["message"], 1200)])
            }
            for (key, text) in partials[id] ?? [:] {
                items.removeAll { $0["id"] as? String == key }
                items.append(Content.assistant(["id": key, "kind": "assistant", "text": text], thread: id, resources: resources, streaming: true))
            }
            let pending = prompts.values.filter { $0.thread == id }
            items += pending.map(\.item)
            if current == "waiting" && pending.isEmpty && !items.contains(where: { $0["requestId"] != nil }) {
                items.append(["id": "waiting-\(id)", "kind": "activity", "text": "请在 Mac 上处理此请求"])
            }
        }
        var remaining = 11_800_000
        for index in items.indices.reversed() {
            let textSize = ["src", "text", "detail"].reduce(0) { $0 + ((items[index][$1] as? String)?.utf8.count ?? 0) }
            if textSize > remaining {
                items[index] = ["id": items[index]["id"] as? String ?? "\(index)", "kind": "activity",
                                "text": "此内容较大，请在 Mac 上查看"]
            } else { remaining -= textSize }
        }
        page["state"] = current
        page["turnId"] = turns[id]
        if first {
            let options = configurations[id]
            addClock(to: &page, thread: id)
            page["canQueue"] = true
            let steerTurn = turns[id] ?? (sharedDaemon && timeline?.open == true ? timeline?.turn : nil)
            page["canSteer"] = steerTurn != nil
            page["steerTurnId"] = steerTurn
            page["queued"] = queued[id]
            page["model"] = timeline?.model ?? options?["model"] as? String
            page["fast"] = timeline?.fast ?? options?["fast"] as? Bool
            page["depth"] = timeline?.depth ?? options?["depth"] as? String
        }
        if first, timeline != nil {
            let order = items.compactMap { $0["id"] as? String }
            if order.count == items.count, Set(order).count == order.count {
                var hashes = [String: Int]()
                for (key, item) in zip(order, items) {
                    hashes[key] = try JSONSerialization.data(withJSONObject: item, options: [.sortedKeys, .withoutEscapingSlashes]).hashValue
                }
                if let previous = params["revision"] as? String,
                   let base = deltas[id]?.first(where: { $0.revision == previous }) {
                    page["baseRevision"] = previous
                    page["order"] = order
                    items = zip(order, items).compactMap { base.hashes[$0] == hashes[$0] ? nil : $1 }
                }
                var versions = deltas[id] ?? []
                versions.removeAll { $0.revision == stamp }
                versions.append((stamp, hashes))
                deltas[id] = Array(versions.suffix(4))
            }
        }
        page["items"] = items
        return page
    }

    private func options(_ session: RemoteCodexSession) async throws -> Object {
        let result = try await session.call("model/list", ["limit": 100])
        var available: [Object] = []
        for entry in result["data"] as? [Object] ?? [] {
            guard let model = entry["model"] as? String, entry["hidden"] as? Bool != true else { continue }
            let depths = (entry["supportedReasoningEfforts"] as? [Object] ?? []).compactMap { $0["reasoningEffort"] as? String }
            let speed = (entry["serviceTiers"] as? [Object] ?? []).compactMap { $0["id"] as? String }
                + (entry["additionalSpeedTiers"] as? [String] ?? [])
            let mapped: Object = [
                "id": model, "name": entry["displayName"] as? String ?? model, "depths": depths,
                "fast": speed.contains("fast") || speed.contains("priority"), "isDefault": entry["isDefault"] as? Bool ?? false
            ]
            models[model] = mapped
            available.append(mapped)
        }
        var catalog: [String: String] = [:]
        if let installed = try? await session.call("plugin/installed", [:], timeout: .seconds(6)) {
            for market in installed["marketplaces"] as? [Object] ?? [] {
                for p in market["plugins"] as? [Object] ?? [] {
                    guard let id = p["id"] as? String, p["enabled"] as? Bool == true, p["installed"] as? Bool == true else { continue }
                    catalog["plugin://" + id] = (p["interface"] as? Object)?["displayName"] as? String ?? p["name"] as? String
                }
            }
        }
        if let installed = try? await session.call("app/installed", [:], timeout: .seconds(6)) {
            for app in installed["apps"] as? [Object] ?? [] {
                guard let id = app["id"] as? String, app["callable"] as? Bool == true else { continue }
                catalog["app://" + id] = app["runtimeName"] as? String ?? id
            }
        }
        tools = catalog
        return ["models": available, "tools": catalog.sorted { $0.value < $1.value }.map { ["id": $0.key, "name": $0.value] }]
    }

    private func messageInputs(_ params: Object) throws -> [Object] {
        let text = (params["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        var inputs: [Object] = []
        if !text.isEmpty { inputs.append(["type": "text", "text": text, "text_elements": [String]()]) }
        if let tool = params["tool"] as? String, !tool.isEmpty {
            guard let name = tools[tool] else { throw RemoteCodexError.detail("请重新选择工具") }
            inputs.append(["type": "mention", "name": name, "path": tool])
        }
        inputs += try Content.attachmentInputs(params["files"] as? [Object] ?? [], root: uploads)
        guard !inputs.isEmpty else { throw RemoteCodexError.detail("请输入消息或添加文件") }
        return inputs
    }

    private func send(_ session: RemoteCodexSession, _ params: Object) async throws -> Object {
        let existingID = params["threadId"] as? String
        let key = existingID ?? "new"
        guard sending.insert(key).inserted else { throw RemoteCodexError.detail("正在发送") }
        var writtenID = existingID
        defer {
            sending.remove(key)
            if let id = writtenID {
                if key != id { sending.remove(id) }
                releaseIfIdle(id)
            }
        }
        var inputs: [Object] = []
        var options: Object = [:]
        if let model = params["model"] as? String, !model.isEmpty {
            guard let supported = models[model] else { throw RemoteCodexError.detail("请刷新模型列表") }
            options["model"] = model
            if let depth = params["depth"] as? String, !depth.isEmpty {
                guard (supported["depths"] as? [String])?.contains(depth) == true else {
                    throw RemoteCodexError.detail("模型不支持此思考深度")
                }
                options["effort"] = depth
            }
            if let fast = params["fast"] as? Bool, supported["fast"] as? Bool == true {
                options["serviceTierForTurn"] = fast ? "fast" : "default"
            }
        }
        let id: String
        if existingID != nil {
            id = try validatedID(params)
            if turns[id] == nil, let timeline = await monitor.timeline(id), timeline.open {
                if !sharedDaemon, params["queueSupported"] as? Bool == true { throw RemoteCodexError.occupied }
                guard sharedDaemon else { throw RemoteCodexError.detail("任务正在桌面执行，可在提问卡片中回答") }
                try await attachRunning(session, id, expected: timeline.turn)
            }
            if let task = releasing[id] { await task.value }
            if !attached.contains(id) {
                let latest = try await latestTurn(session, id)
                if latest?["status"] as? String == "inProgress", !sharedDaemon {
                    if params["queueSupported"] as? Bool == true { throw RemoteCodexError.occupied }
                    throw RemoteCodexError.detail("该任务正在另一个客户端执行，请在 Mac 上引导")
                }
                try await attach(session, id)
                if latest?["status"] as? String == "inProgress" { turns[id] = latest?["id"] as? String }
            }
            if params["mode"] as? String == "steer", turns[id] == nil || params["expectedTurnId"] == nil {
                throw RemoteCodexError.detail("原任务已结束，请核对后再发送")
            }
            if let expected = params["expectedTurnId"] as? String, turns[id] != expected {
                throw RemoteCodexError.detail("原任务已更新，请核对后再发送")
            }
            if turns[id] != nil, params["mode"] as? String == "follow" { throw RemoteCodexError.occupied }
            inputs = try messageInputs(params)
        } else {
            inputs = try messageInputs(params)
            let cwd = params["cwd"] as? String ?? ""
            var args: Object = [:]
            if !cwd.isEmpty {
                guard let project = workspaces[cwd] else { throw RemoteCodexError.detail("请重新选择项目") }
                args["cwd"] = cwd
                if !project.isEmpty { args["projectId"] = project }
            } else {
                try FileManager.default.createDirectory(at: nonProject, withIntermediateDirectories: true,
                                                        attributes: [.posixPermissions: 0o700])
                args["cwd"] = nonProject.path
            }
            let started = try await session.call("thread/start", subscription(args))
            guard let raw = started["thread"] as? Object, let created = raw["id"] as? String else {
                throw RemoteCodexError.detail("新建对话失败")
            }
            id = created
            writtenID = id
            sending.insert(id)
            seen.insert(id)
            attached.insert(id)
        }
        if let turn = turns[id] {
            _ = try await session.call("turn/steer", ["threadId": id, "input": inputs, "expectedTurnId": turn])
            return ["threadId": id, "turnId": turn]
        }
        options["threadId"] = id
        options["input"] = inputs
        let turn = try await startTurn(session, id: id, args: options)
        var info: Object = [:]
        info["model"] = options["model"]
        info["depth"] = options["effort"]
        if let tier = options["serviceTierForTurn"] as? String { info["fast"] = tier == "fast" }
        configurations[id] = info
        return ["threadId": id, "turnId": turn]
    }
}

extension RemoteCodex {
    private func updateQueue(_ id: String, _ ids: [String]) {
        guard (queued[id] ?? []) != ids else { return }
        for token in queued[id] ?? [] where !ids.contains(token) { following.remove(token) }
        queued[id] = ids.isEmpty ? nil : ids
        changed(id)
        emit(["event": "thread", "threadId": id, "refresh": true])
    }

    private func pendingQueue(_ session: RemoteCodexSession, _ id: String) async throws -> [String] {
        let previous = queued[id] ?? []
        let result = try await session.call("thread/queue/list", ["threadId": id, "limit": 5], timeout: .seconds(5))
        guard let rows = result["data"] as? [Object], session === connection else { throw RemoteCodexError.disconnected }
        let pending = rows.compactMap { $0["id"] as? String }
        if result["nextCursor"] as? String == nil, queued[id] == previous {
            updateQueue(id, previous.filter(pending.contains))
        }
        return pending
    }

    private func enqueue(_ session: RemoteCodexSession, _ params: Object) async throws -> Object {
        let id = try validatedID(params)
        guard sending.insert(id).inserted else { throw RemoteCodexError.detail("正在发送") }
        defer { sending.remove(id); releaseIfIdle(id) }
        guard !prompts.values.contains(where: { $0.thread == id }), !cards.values.contains(where: { $0.thread == id }) else {
            throw RemoteCodexError.detail("请先回答当前提问")
        }
        let messageID = UUID().uuidString.lowercased()
        let reply = try await session.call("thread/queue/add", [
            "threadId": id, "clientUserMessageId": messageID, "input": try messageInputs(params)
        ])
        guard let item = reply["queuedSubmission"] as? Object, item["clientUserMessageId"] as? String == messageID,
              let token = item["id"] as? String else {
            throw RemoteCodexError.detail("请在 Mac 核对队列后再发送")
        }
        updateQueue(id, (queued[id] ?? []) + [token])
        if params["mode"] as? String == "follow" {
            following.insert(token)
            followQueue(session, id)
        }
        return ["threadId": id, "queued": token]
    }

    // Only start a submission we just queued, and only while it still heads the server queue.
    private func followQueue(_ session: RemoteCodexSession, _ id: String) {
        guard queueWorkers[id] == nil else { return }
        queueWorkers[id] = Task { [weak self, weak session] in
            var delay = 1
            defer { if !Task.isCancelled { self?.queueWorkers[id] = nil } }
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                guard let self, let session, self.connection === session, let token = self.queued[id]?.first(where: self.following.contains) else { return }
                delay = min(15, delay * 2)
                if self.turns[id] != nil || self.sending.contains(id) || self.prompts.values.contains(where: { $0.thread == id }) ||
                    self.cards.values.contains(where: { $0.thread == id }) { continue }
                do {
                    let result = try await self.queuedAction(session, ["threadId": id, "token": token, "action": "start"], automatic: true)
                    if !result.isEmpty { delay = 1 }
                } catch RemoteCodexError.occupied { continue }
                catch { return }
            }
        }
    }

    private func queuedAction(_ session: RemoteCodexSession, _ params: Object, automatic: Bool = false) async throws -> Object {
        let id = try validatedID(params)
        guard let token = params["token"] as? String, queued[id]?.contains(token) == true else {
            throw RemoteCodexError.detail("队列已更新，请查看原对话")
        }
        guard sending.insert(id).inserted else { throw RemoteCodexError.detail("正在发送") }
        defer { sending.remove(id); releaseIfIdle(id) }
        let args: Object = ["threadId": id, "queuedSubmissionId": token]
        if params["action"] as? String == "cancel" {
            let result = try await session.call("thread/queue/delete", args)
            guard result["deleted"] as? Bool == true else { throw RemoteCodexError.detail("消息已离开队列") }
            updateQueue(id, (queued[id] ?? []).filter { $0 != token })
            return ["cancelled": true]
        }
        guard params["action"] as? String == "start", turns[id] == nil,
              try await pendingQueue(session, id).first == token else {
            if automatic { return [:] }
            throw RemoteCodexError.detail("前面还有任务，请等待原对话执行")
        }
        let previous = try await latestTurn(session, id)
        guard previous?["status"] as? String != "inProgress" else {
            if automatic { return [:] }
            throw RemoteCodexError.detail("原任务仍在执行")
        }
        let completed = completedTurns[id]
        try await attach(session, id)
        // Resume can dequeue the message before the first turn/started event arrives.
        if turns[id] == nil, completedTurns[id] == completed {
            let remaining = try await pendingQueue(session, id)
            if remaining.first == token, turns[id] == nil, completedTurns[id] == completed {
                do { _ = try await startTurn(session, id: id, args: args, queued: true) }
                catch RemoteCodexError.rpc(let code) {
                    if try await pendingQueue(session, id).contains(token) { throw RemoteCodexError.rpc(code) }
                }
            }
            for _ in 0..<40 {
                if turns[id] != nil || completedTurns[id] != completed { break }
                try await Task.sleep(for: .milliseconds(50))
            }
            if turns[id] == nil, completedTurns[id] == completed {
                guard let latest = try await latestTurn(session, id), let next = latest["id"] as? String,
                      next != previous?["id"] as? String else {
                    throw RemoteCodexError.detail("未确认任务启动，请刷新原对话")
                }
                if latest["status"] as? String == "inProgress", completedTurns[id] != next { turns[id] = next }
            }
        }
        updateQueue(id, (queued[id] ?? []).filter { $0 != token })
        return ["threadId": id]
    }

    private func attachRunning(_ session: RemoteCodexSession, _ id: String, expected: String?) async throws {
        guard sharedDaemon, let expected,
              let thread = try await session.call("thread/read", ["threadId": id, "includeTurns": false])["thread"] as? Object,
              (thread["status"] as? Object)?["type"] as? String == "active",
              let latest = try await latestTurn(session, id), latest["id"] as? String == expected,
              latest["status"] as? String == "inProgress" else {
            throw RemoteCodexError.detail("此任务由桌面窗口单独运行")
        }
        try await attach(session, id)
        turns[id] = expected
    }

    private func answerDesktop(_ session: RemoteCodexSession, _ params: Object, key: String) async throws -> Object {
        let stale = RemoteCodexError.detail("提问已更新，请刷新对话")
        guard let card = cards[key], let id = params["threadId"] as? String, card.thread == id,
              let answers = params["answers"] as? [String: [String]], submitted[key] == nil,
              sending.insert(id).inserted else { throw stale }
        defer {
            sending.remove(id)
            releaseIfIdle(id)
        }
        let replies = try Content.replies(questions: card.questions, answers: answers)
        let text = try Content.replyText(call: card.call, replies: replies)
        let answer = replies.map(\.text).joined(separator: "\n")
        func current() async throws -> DesktopTimeline {
            guard let snapshot = await monitor.timeline(id), snapshot.turn == card.turn, snapshot.questions.contains(card.call),
                  cards[key] != nil, connection === session else { throw stale }
            return snapshot
        }
        let input: [Object] = [["type": "text", "text": text, "text_elements": [String]()]]
        if card.fromService {
            guard let expected = card.turn, connection === session else { throw stale }
            if let turn = turns[id] {
                guard turn == expected else { throw stale }
                _ = try await session.call("turn/steer", ["threadId": id, "input": input, "expectedTurnId": turn])
            } else {
                guard let previous = try await latestTurn(session, id), previous["id"] as? String == expected,
                      cards[key] != nil else { throw stale }
                if previous["status"] as? String == "inProgress" {
                    try await attachRunning(session, id, expected: expected)
                    _ = try await session.call("turn/steer", ["threadId": id, "input": input, "expectedTurnId": expected])
                } else {
                    try await attach(session, id)
                    guard cards[key] != nil, turns[id] == nil, connection === session,
                          try await latestTurn(session, id)?["id"] as? String == expected else { throw stale }
                    _ = try await startTurn(session, id: id, args: ["threadId": id, "input": input])
                }
            }
            return finishAnswer(id, key, answer)
        }
        let snapshot = try await current()
        if snapshot.open && turns[id] == nil && sharedDaemon {
            do { try await attachRunning(session, id, expected: card.turn) }
            catch RemoteCodexError.detail { }
            catch RemoteCodexError.occupied { }
        }
        if let turn = turns[id] {
            guard turn == card.turn else { throw stale }
            _ = try await session.call("turn/steer", ["threadId": id, "input": input, "expectedTurnId": turn])
        } else if snapshot.open {
            guard desktopAnswersEnabled else {
                throw RemoteCodexError.detail("请在 Mac 的「手机控制」开启「允许手机操作桌面提问卡片」")
            }
            try await DesktopQuestionControl.submit(home: home, thread: id, replies: replies) {
                guard self.desktopAnswersEnabled, try await current().open else { throw stale }
            }
            var received = false
            for _ in 0..<30 {
                try await Task.sleep(for: .milliseconds(160))
                if let fresh = await monitor.timeline(id), Content.received(replies, call: card.call, in: fresh.items) {
                    received = true
                    break
                }
            }
            guard received else { throw RemoteCodexError.detail("尚未收到桌面回执，请查看原对话") }
        } else {
            guard snapshot.state == "idle" || snapshot.state == "paused" else { throw stale }
            let last = try await latestTurn(session, id)
            guard last?["status"] as? String != "inProgress", last?["id"] as? String == card.turn else { throw stale }
            try await attach(session, id)
            guard try await !current().open, turns[id] == nil else { throw stale }
            _ = try await startTurn(session, id: id, args: ["threadId": id, "input": input])
        }
        return finishAnswer(id, key, answer)
    }

    private func finishAnswer(_ id: String, _ key: String, _ answer: String) -> Object {
        submitted[key] = answer
        cards[key] = nil
        changed(id)
        let state = turns[id] == nil ? (liveState[id] ?? "idle") : "running"
        var event: Object = ["event": "thread", "threadId": id, "resolved": key, "state": state, "refresh": true]
        event["turnId"] = turns[id]
        emit(event)
        return ["state": state]
    }
}
