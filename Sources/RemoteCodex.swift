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
    private var connection: RemoteCodexSession?
    private var startup: Task<RemoteCodexSession, Error>?
    private var generation = 0
    private var projects: [String: String] = [:]
    private var workspaces: [String: String] = [:]
    private var seen: Set<String> = []
    private var tools: [String: String] = [:]
    private var models: [String: Object] = [:]
    private var sending: Set<String> = []
    private var attached: Set<String> = []
    private var storedStatus: [String: (updated: Int, state: String)] = [:]
    private var nonProject: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Switchly/Chats", isDirectory: true)
    }
    private var uploads: URL { FileManager.default.temporaryDirectory.appendingPathComponent("SwitchlyAttachments") }
    var sharedDaemon = false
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
        self.home = home ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex")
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
        lastDelta.removeAll()
        projects.removeAll()
        workspaces.removeAll()
        seen.removeAll()
        attached.removeAll()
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
        let session = try await connect()
        switch request["method"] as? String {
        case "threads": return try await list(session, params)
        case "thread": return try await history(session, params)
        case "options": return try await options(session)
        case "send": return try await send(session, params)
        case "answer": return try await answer(session, params)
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

    private func list(_ session: RemoteCodexSession, _ params: Object) async throws -> Object {
        var args: Object = ["limit": 60, "sortKey": "updated_at", "archived": false, "useStateDbOnly": true]
        if let cursor = params["cursor"] as? String { args["cursor"] = cursor }
        if args["cursor"] == nil, let response = try? await session.call("project/list", ["limit": 100]) {
            for project in response["data"] as? [Object] ?? [] {
                if let id = project["id"] as? String { projects[id] = project["name"] as? String }
            }
        }
        let result = try await session.call("thread/list", args)
        let threads = result["data"] as? [Object] ?? []
        for thread in threads.prefix(5) where (thread["status"] as? Object)?["type"] as? String == "notLoaded" {
            guard let id = thread["id"] as? String, let updated = thread["updatedAt"] as? Int,
                  storedStatus[id]?.updated != updated || storedStatus[id]?.state == "running" else { continue }
            guard let latest = try? await latestTurn(session, id, timeout: .seconds(2)) else { break }
            storedStatus[id] = (updated, Content.state(thread, latestTurn: latest))
        }
        let rows: [Object] = threads.compactMap { thread in
            guard let id = thread["id"] as? String else { return nil }
            seen.insert(id)
            let dir = thread["cwd"] as? String ?? ""
            let pid = thread["projectId"] as? String ?? ""
            let nonProjectPaths = ["", NSHomeDirectory(), nonProject.path, home.path]
            let unassigned = thread["projectId"] is NSNull && !projects.isEmpty
            let project = projects[pid] ?? ((unassigned || nonProjectPaths.contains(dir)) ? "" : (dir as NSString).lastPathComponent)
            let preview = Content.clip(thread["preview"], 150)
            let title = Content.clip(thread["name"], 160)
            var row: Object = [
                "id": id, "title": title.isEmpty ? (preview.isEmpty ? "新对话" : preview) : title,
                "project": project, "state": state(for: thread),
                "snippet": preview, "updatedAt": thread["updatedAt"] as? Int ?? 0
            ]
            if !project.isEmpty, !dir.isEmpty {
                workspaces[dir] = pid
                row["cwd"] = dir
            }
            return row
        }
        var page: Object = ["threads": rows]
        page["cursor"] = result["nextCursor"] as? String
        return page
    }

    private func state(for thread: Object, latest: Object? = nil) -> String {
        let id = thread["id"] as? String ?? ""
        if prompts.values.contains(where: { $0.thread == id }) { return "waiting" }
        if (thread["status"] as? Object)?["type"] as? String == "notLoaded" {
            if let latest, let updated = thread["updatedAt"] as? Int {
                storedStatus[id] = (updated, Content.state(thread, latestTurn: latest))
            }
            if let snapshot = storedStatus[id], snapshot.updated == thread["updatedAt"] as? Int { return snapshot.state }
        }
        return liveState[id] ?? Content.state(thread, latestTurn: latest)
    }

    private func attach(_ session: RemoteCodexSession, _ id: String) async throws {
        guard !attached.contains(id) else { return }
        let response = try await session.call("thread/resume", ["threadId": id, "excludeTurns": true])
        guard (response["thread"] as? Object)?["id"] as? String == id else {
            throw RemoteCodexError.detail("无法连接原会话")
        }
        attached.insert(id)
    }

    func detach(_ id: String) { attached.remove(id) }

    private func latestTurn(_ session: RemoteCodexSession, _ id: String, timeout: Duration = .seconds(22)) async throws -> Object? {
        let result = try await session.call("thread/turns/list", [
            "threadId": id, "limit": 1, "sortDirection": "desc", "itemsView": "notLoaded"
        ], timeout: timeout)
        return (result["data"] as? [Object])?.first
    }

    private func history(_ session: RemoteCodexSession, _ params: Object) async throws -> Object {
        let id = try validatedID(params)
        let response = try await session.call("thread/read", ["threadId": id, "includeTurns": false])
        guard let thread = response["thread"] as? Object, thread["id"] as? String == id else {
            throw RemoteCodexError.detail("对话已不可用")
        }
        if sharedDaemon, (thread["status"] as? Object)?["type"] as? String == "active" {
            try? await attach(session, id)
        }
        var latest: Object?
        var raw: [Object] = []
        var page: Object = [:]
        do {
            var args: Object = ["threadId": id, "limit": 100, "sortDirection": "desc"]
            args["cursor"] = params["cursor"] as? String
            latest = try await latestTurn(session, id)
            let result = try await session.call("thread/items/list", args)
            raw = (result["data"] as? [Object] ?? []).reversed().compactMap { $0["item"] as? Object }
            page["cursor"] = result["nextCursor"] as? String
        } catch RemoteCodexError.rpc where params["cursor"] == nil {
            let response = try await session.call("thread/read", ["threadId": id, "includeTurns": true])
            let turns = (response["thread"] as? Object)?["turns"] as? [Object] ?? []
            latest = turns.last
            raw = turns.suffix(25).flatMap { $0["items"] as? [Object] ?? [] }
        }
        let current = state(for: thread, latest: latest)
        if attached.contains(id), latest?["status"] as? String == "inProgress",
           let turn = latest?["id"] as? String, turns[id] == nil { turns[id] = turn }
        var items = raw.flatMap(Content.item)
        if params["cursor"] == nil {
            if let error = latest?["error"] as? Object {
                items.append(["id": "failure-\(latest?["id"] as? String ?? id)", "kind": "error",
                              "text": Content.clip(error["message"], 1200)])
            }
            for (key, text) in partials[id] ?? [:] {
                items.removeAll { $0["id"] as? String == key }
                items.append(["id": key, "kind": "assistant", "text": text])
            }
            let pending = prompts.values.filter { $0.thread == id }
            items += pending.map(\.item)
            if current == "waiting" && pending.isEmpty {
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

    private func send(_ session: RemoteCodexSession, _ params: Object) async throws -> Object {
        let existingID = params["threadId"] as? String
        let key = existingID ?? "new"
        guard sending.insert(key).inserted else { throw RemoteCodexError.detail("正在发送") }
        defer { sending.remove(key) }
        let text = (params["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        var inputs: [Object] = []
        if !text.isEmpty { inputs.append(["type": "text", "text": text, "text_elements": [String]()]) }
        if let tool = params["tool"] as? String, !tool.isEmpty {
            guard let name = tools[tool] else { throw RemoteCodexError.detail("请重新选择工具") }
            inputs.append(["type": "mention", "name": name, "path": tool])
        }
        inputs += try Content.attachmentInputs(params["files"] as? [Object] ?? [], root: uploads)
        guard !inputs.isEmpty else { throw RemoteCodexError.detail("请输入消息或添加文件") }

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
            if !attached.contains(id) {
                let latest = try await latestTurn(session, id)
                if latest?["status"] as? String == "inProgress", !sharedDaemon {
                    throw RemoteCodexError.detail("该任务正在另一个客户端执行，请在 Mac 上引导")
                }
                try await attach(session, id)
                if latest?["status"] as? String == "inProgress" { turns[id] = latest?["id"] as? String }
            }
        } else {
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
            let started = try await session.call("thread/start", args)
            guard let raw = started["thread"] as? Object, let created = raw["id"] as? String else {
                throw RemoteCodexError.detail("新建对话失败")
            }
            id = created
            seen.insert(id)
            attached.insert(id)
        }
        if let turn = turns[id] {
            _ = try await session.call("turn/steer", ["threadId": id, "input": inputs, "expectedTurnId": turn])
            return ["threadId": id, "turnId": turn]
        }
        options["threadId"] = id
        options["input"] = inputs
        let started = try await session.call("turn/start", options)
        let turn = (started["turn"] as? Object)?["id"] as? String
        var response: Object = ["threadId": id]
        if let turn {
            turns[id] = turn
            liveState[id] = "running"
            response["turnId"] = turn
        }
        return response
    }
}
