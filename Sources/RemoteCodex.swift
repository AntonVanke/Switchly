import AppKit
import CryptoKit
import Foundation

@MainActor
final class RemoteCodex {
    typealias Object = [String: Any]
    typealias Content = RemoteCodexContent

    struct Card {
        let thread: String
        let call: String
        let turn: String
        let questions: [Object]
    }
    private let home: URL
    private let index: DesktopIndex
    private let monitor: DesktopMonitor
    private let emit: @MainActor (Object) -> Void
    private let resources: RemoteCodexResources
    private var watching: Task<Void, Never>?
    private var watchlist = [String: Date]()
    private var observed = [String: DesktopTimeline]()
    private var versions = [String: String]()
    private var deltas = [String: [(revision: String, hashes: [String: Int])]]()
    private var projects = DesktopProjects()
    private var epoch = UUID()
    private var operation: UUID?
    private var queuedReceipts = [UUID:RemoteFollowQueue.Entry]()
    private var pendingReceipts = [UUID: ReceiptProof]()
    private var pendingAnswers = [UUID: PendingAnswer]()
    private var confirmed = [String: String]()
    private var latestReceipt = [String: String]()
    private(set) var cards = [String: Card]()
    var desktopAnswersEnabled = false
    let followUps: RemoteFollowQueue
    var accountIdentity: (() -> Int?)?
    var desktopTasksEnabled = false {
        didSet { if !desktopTasksEnabled { followUps.pauseAll() } }
    }
    var accountIssue: (() -> String?)?
    var pressResume: (@MainActor (NSRunningApplication, String, () async -> Bool) async -> Bool)?
    var hasStandaloneWork: Bool { false }
    var hasPendingFollows: Bool { !followUps.armedThreads.isEmpty || !queuedReceipts.isEmpty }

    init(home: URL? = nil, followUps: RemoteFollowQueue = RemoteFollowQueue(), emit: @escaping @MainActor (Object) -> Void) {
        let folder = home ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex")
        self.home = folder
        self.followUps = followUps
        self.emit = emit
        index = DesktopIndex(home: folder)
        monitor = DesktopMonitor(home: folder)
        resources = RemoteCodexResources(home: folder)
    }

    func stop() {
        followUps.pauseAll()
        epoch = UUID()
        watching?.cancel()
        watching = nil
        watchlist.removeAll()
        observed.removeAll()
        versions.removeAll()
        deltas.removeAll()
        cards.removeAll()
        confirmed.removeAll()
        latestReceipt.removeAll()
        queuedReceipts.removeAll()
        pendingReceipts.removeAll()
        pendingAnswers.removeAll()
        resources.clear()
    }

    private func thread(_ params: Object) throws -> DesktopIndex.Thread {
        guard let id = params["threadId"] as? String, UUID(uuidString: id) != nil,
              let row = index.threads(id: id).first, index.file(id) != nil else {
            throw RemoteCodexError.detail("请重新选择本机对话")
        }
        return row
    }

    func handoffThread(_ id: String) throws -> Object {
        let row = try thread(["threadId": id])
        let project = projects.project(row.id, id: row.project, directory: row.directory)
        let title = Content.clip(Content.messageText(row.name).body, 160)
        var info: Object = ["id": row.id, "title": title.isEmpty ? "新对话" : title, "project": project?.name ?? ""]
        info["projectId"] = project?.id
        info["cwd"] = project?.paths.first
        return info
    }

    func handle(_ request: Object, device: String = "") async throws -> Object {
        let params = request["params"] as? Object ?? [:]
        guard let method = request["method"] as? String else { throw RemoteCodexError.detail("操作无效") }
        switch method {
        case "resource": return try await resources.fetch(params)
        case "threads": return try await list(params)
        case "projects":
            projects = await monitor.projects()
            var result: Object = ["projects":projects.catalog]
            result["blockedReason"] = blocked(submitting:false)
            return result
        case "thread", "threadActions": return try await history(try thread(params), params, actionsOnly: method == "threadActions", device:device)
        case "options": return try await options(params)
        case "goal" where params["objective"] == nil:
            let id = try thread(params).id
            guard let row = index.rows("goals_1.sqlite", "SELECT objective,status FROM thread_goals WHERE thread_id=?", id).first else {
                return [:]
            }
            return ["goal":["objective":row[0],"status":row[1]]]
        case "createProject","setModel","send","enqueue","stop","continueTask","answer","queued":
            // An enqueue writes only the phone queue. It can run while a prior
            // entry owns the composer, without releasing that operation's lock.
            let exclusive = method != "enqueue"
            guard !exclusive || operation == nil else { throw RemoteCodexError.detail("Mac 正在处理另一项操作") }
            let ticket = epoch
            if exclusive { operation = ticket }
            defer { if exclusive { operation = nil } }
            let localToken = (params["token"] as? String).flatMap { $0.hasPrefix("follow-") ? $0 : nil }
            if method == "queued", let token = localToken,
               let action = params["action"] as? String, ["cancel","edit","reorder"].contains(action) {
                let id = try thread(params).id
                try followUps.manage(id,device:device,token:token,params:params)
                queueChanged(id)
                return [:]
            }
            let answer = method == "answer"
            let settings = method == "setModel"
            guard let owner = DesktopOwner.current() else { throw RemoteCodexError.detail("请先在 Mac 打开 ChatGPT 和 Codex") }
            func validate() async throws {
                try Task.checkCancellation()
                if let reason = blocked(answer: answer, submitting: method != "stop" && !settings && method != "createProject") {
                    throw RemoteCodexError.detail(reason)
                }
                guard epoch == ticket, owner == DesktopOwner.current() else { throw RemoteCodexError.disconnected }
            }
            try await validate()
            if method == "createProject" {
                let previous = await monitor.projects()
                let name = try previous.proposedName(params["name"] as? String ?? "")
                try await DesktopQuestionControl.createProject(try owner.application(),name:name,beforeCreate:{
                    _ = try await self.monitor.projects().proposedName(name)
                },validate:validate)
                for _ in 0..<55 {
                    try await Task.sleep(for:.milliseconds(150))
                    try await validate()
                    let catalog = await monitor.projects()
                    let matches = catalog.ordered.filter { $0.name == name && previous.byID[$0.id] == nil }
                    if matches.count == 1, let added = matches.first,
                       let record = catalog.catalog.first(where:{ $0["id"] as? String == added.id && $0["issue"] == nil }) {
                        projects = catalog
                        return ["project":record]
                    }
                }
                throw RemoteCodexError.detail("尚未在 Mac 找到新项目，请刷新项目列表核对")
            }
            if settings { return try await setModel(params, owner: owner, validate: validate) }
            if method == "enqueue" {
                return try await enqueue(params,device:device,owner:owner,validate:validate)
            }
            if method == "queued", let token = localToken {
                let id = try thread(params).id
                let action = params["action"] as? String
                guard action == "steer" || action == "start" && followUps.items(id).first?.token == token,
                      let turn = params["expectedTurnId"] as? String else {
                    throw RemoteCodexError.detail("请重新查看队列")
                }
                return try await submitQueued(id,device:device,token:token,turn:turn,steering:action == "steer",
                                              owner:owner,validate:validate)
            }
            if method == "send" {
                do { return try await compose(params, owner: owner, validate: validate) }
                catch RemoteCodexError.unconfirmed(let reason) { return ["unconfirmed":reason] }
            }
            let row = try thread(params)
            return try await control(method, row, params, owner: owner, validate: validate)
        default: throw RemoteCodexError.detail("请在 Mac 的 ChatGPT 中操作")
        }
    }

    private func blocked(answer: Bool = false, submitting: Bool = true) -> String? {
        guard answer ? desktopAnswersEnabled : desktopTasksEnabled else {
            return answer ? "请在 Mac 的「手机控制」允许操作桌面提问卡片" : "请在 Mac 的「手机控制」允许手机操作桌面对话"
        }
        if let issue = DesktopQuestionControl.sessionIssue { return issue }
        guard AXIsProcessTrusted() else { return "请在 Mac 的「隐私与安全性 → 辅助功能」允许 Switchly" }
        guard DesktopOwner.current() != nil else { return "请先在 Mac 打开 ChatGPT 和 Codex" }
        return submitting ? accountIssue?() : nil
    }

    private func state(_ timeline: DesktopTimeline?) -> String {
        if let timeline, timeline.open && !timeline.questions.isEmpty { return "waiting" }
        return timeline?.state ?? "idle"
    }

    private func follow(_ ids: [String]) async {
        for id in ids { watchlist[id] = Date() }
        if watching == nil {
            watching = Task { [weak self] in
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .milliseconds(800)) } catch { return }
                    await self?.tick()
                }
            }
        }
        for id in ids where observed[id] == nil { observed[id] = await monitor.timeline(id) }
    }

    private func tick() async {
        watchlist = watchlist.filter { $0.value.timeIntervalSinceNow > -60 }
        let armed = followUps.armedThreads
        let snapshots = await monitor.watch(Set(watchlist.keys).union(armed))
        guard !Task.isCancelled else { return }
        let before = observed
        observed = snapshots
        for (id, fresh) in snapshots where before[id]?.revision != fresh.revision
            || state(before[id]) != state(fresh) || before[id]?.pauseReason != fresh.pauseReason {
            versions[id] = nil
            var change: Object = ["event":"thread","threadId":id,"state":state(fresh),"refresh":true]
            change["turnId"] = fresh.open ? fresh.turn : nil
            change["lastTurnId"] = fresh.turn
            addClock(&change, fresh)
            emit(change)
        }
        for id in before.keys where snapshots[id] == nil {
            versions[id] = nil
            deltas[id] = nil
            cards = cards.filter { $0.value.thread != id }
        }
        for (token,entry) in queuedReceipts {
            guard followUps.items(entry.thread).contains(where:{ $0.token == entry.token }) else {
                queuedReceipts[token] = nil
                continue
            }
            let result = await recheckReceipt(token)
            guard !Task.isCancelled, queuedReceipts[token] != nil else { continue }
            if let turn = result?["turnId"] as? String {
                followUps.finish(entry,nextTurn:turn)
                queueChanged(entry.thread)
            } else if pendingReceipts[token] == nil {
                followUps.hold(entry,reason:"未收到回执，请核对原对话，勿重复发送",state:.unconfirmed)
                queueChanged(entry.thread)
            }
            if pendingReceipts[token] == nil { queuedReceipts[token] = nil }
        }
        if operation == nil && !armed.isEmpty {
            await advanceQueue(snapshots, watched:armed)
        }
    }

    private func addClock(_ page: inout Object, _ timeline: DesktopTimeline?) {
        page["startedAt"] = timeline?.startedAt
        page["durationMs"] = timeline?.durationMs
        if timeline?.modelBusy == true, accountIssue?() == nil { page["modelBusy"] = true }
    }

    private func list(_ params: Object) async throws -> Object {
        let offset = max(0, Int(params["cursor"] as? String ?? "") ?? 0)
        if offset == 0 { projects = await monitor.projects() }
        let rows = index.threads(offset: offset)
        await follow(rows.prefix(60).filter { Date().timeIntervalSince1970 - Double($0.updated) < 86400 }.map(\.id))
        let threads: [Object] = rows.prefix(60).map { row in
            let project = projects.project(row.id, id: row.project, directory: row.directory)
            let preview = Content.clip(Content.messageText(row.preview).body, 150)
            let title = Content.clip(Content.messageText(row.name).body, 160)
            var result: Object = ["id":row.id, "title":title.isEmpty ? (preview.isEmpty ? "新对话" : preview) : title,
                "project":project?.name ?? "", "state":state(observed[row.id]), "snippet":preview, "updatedAt":row.updated]
            if let project {
                result["projectId"] = project.id
                result["cwd"] = project.paths.first
            }
            if params["watch"] as? Bool == true, observed[row.id]?.approvals.isEmpty == false {
                result["state"] = "approval"
            }
            addClock(&result, observed[row.id])
            return result
        }
        var result: Object = ["threads":threads, "canPrefetch":true]
        if rows.count > 60 { result["cursor"] = String(offset + 60) }
        if offset == 0 {
            result["projects"] = projects.catalog
            let stamp = String(try JSONSerialization.data(withJSONObject: result, options: .sortedKeys).hashValue)
            if params["revision"] as? String == stamp { return ["revision":stamp, "unchanged":true] }
            result["revision"] = stamp
        }
        return result
    }

    private func history(_ row: DesktopIndex.Thread, _ params: Object, actionsOnly: Bool, device:String) async throws -> Object {
        let id = row.id
        let first = params["cursor"] == nil
        let prefetch = params["prefetch"] as? Bool == true
        if first && !prefetch { await follow([id]) }
        let timeline = first ? await monitor.timeline(id) : nil
        if first && !prefetch { observed[id] = timeline }
        let current = state(timeline)
        var page: Object = ["threadId":id, "state":current]
        page["lastTurnId"] = timeline?.turn
        if first && projects.ordered.isEmpty { projects = await monitor.projects() }
        if let project = projects.project(id, id:row.project, directory:row.directory) {
            page["project"] = project.name
            page["projectId"] = project.id
            page["cwd"] = project.paths.first
        } else {
            page["project"] = ""
        }
        if first && !prefetch {
            addClock(&page, timeline)
            let active = timeline?.open == true ? timeline?.turn : nil
            var reason = blocked(submitting: false)
            if reason == nil, let issue = accountIssue?() {
                reason = issue
                page["accountBlocked"] = true
            }
            reason = reason ?? timeline?.pauseReason
            if timeline?.turn == nil && reason == nil { reason = "等待 Mac 同步当前轮次" }
            page["blockedReason"] = reason
            page["turnId"] = active
            page["steerTurnId"] = active
            page["followQueue"] = true
            page["canQueue"] = reason == nil && current != "waiting"
            page["canSteer"] = active != nil && reason == nil && current != "waiting"
            page["canStop"] = active != nil && desktopTasksEnabled && DesktopQuestionControl.sessionIssue == nil && AXIsProcessTrusted()
            page["sendReceipts"] = true
            page["answerReceipts"] = true
            let model = timeline?.model ?? row.model
            page["model"] = model
            page["depth"] = timeline?.depth ?? (model == row.model ? row.depth : nil)
            page["fast"] = timeline?.fast
            if current == "paused" || current == "failed" { page["resumeTurnId"] = timeline?.turn }
            let queue = index.queue(id)
            let held = followUps.items(id)
            if active == nil && (!queue.isEmpty || !held.isEmpty) && reason == nil {
                page["blockedReason"] = "Mac 队列中仍有待发消息，请先核对队列"
                page["queueBlocksSend"] = true
                page["canQueue"] = false
            }
            page["queued"] = queue.map(\.token) + held.map(\.token)
            let canSteer = active != nil && reason == nil && current != "waiting"
            page["queueItems"] = queue.map { $0.desktopSummary(active:canSteer) } + held.enumerated().map { i, entry in
                entry.summary(owned:device == entry.device,active:canSteer,first:i == 0 && queue.isEmpty && active == nil && reason == nil)
            }
            if actionsOnly { return page }
        }
        let failure = (current == "failed" || current == "paused") ? timeline?.failureMessage : nil
        let stamp = "\(epoch)-\(timeline?.revision ?? 0)-\(latestReceipt[id] ?? "")-\(failure?.hashValue ?? 0)-\(try JSONSerialization.data(withJSONObject: page, options: .sortedKeys).hashValue)"
        if first, !prefetch, params["revision"] as? String == stamp, versions[id] == stamp {
            return ["unchanged":true,"revision":stamp]
        }
        let before = Int64(params["cursor"] as? String ?? "") ?? Int64.max
        let records = index.historyPage(id, before: before)
        let count = prefetch ? 20 : 100
        let recent = records.prefix(count)
        if records.count > count { page["cursor"] = recent.last?.first }
        var raw = recent.reversed().compactMap { record -> Object? in
            guard var entry = try? JSONSerialization.jsonObject(with: Data(record[1].utf8)) as? Object else { return nil }
            entry["desktopTurn"] = record[2]
            return entry
        }
        if first, let timeline {
            raw = Content.mergingDesktop(timeline.items, into: raw)
        }
        let forWatch = params["watch"] as? Bool == true
        var items = Content.transcript(raw, thread:id, resources:forWatch ? nil : resources, directory:row.directory)
        if first && !prefetch {
            cards = cards.filter { $0.value.thread != id }
            for index in items.indices {
                guard let call = items[index]["id"] as? String else { continue }
                if let client = confirmed[id + "/" + call] { items[index]["clientMessageId"] = client }
                guard items[index]["kind"] as? String == "question", items[index]["answered"] == nil,
                      let questions = items[index]["questions"] as? [Object], let timeline, timeline.open,
                      timeline.questions.contains(call), let turn = timeline.turn else { continue }
                let key = id + "/" + call
                cards[key] = Card(thread:id, call:call, turn:turn, questions:questions)
                items[index]["requestId"] = key
            }
            if let turn = timeline?.turn, let message = failure {
                items.append(["id":"failure-" + turn, "kind":"error", "turnId":turn, "text":message])
            }
            if forWatch {
                page["watchApproval"] = timeline?.approvals.isEmpty == false
                page["items"] = items
                return page
            }
            versions[id] = stamp
            page["revision"] = stamp
        }
        var remaining = 11_800_000
        for index in items.indices.reversed() {
            let textSize = ["src","text","detail"].reduce(0) { $0 + ((items[index][$1] as? String)?.utf8.count ?? 0) }
            if textSize > remaining {
                let turn = items[index]["turnId"]
                items[index] = ["id":items[index]["id"] as? String ?? "\(index)", "kind":"activity","text":"此内容较大，请在 Mac 上查看"]
                items[index]["turnId"] = turn
            } else { remaining -= textSize }
        }
        if first && !prefetch {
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
}

extension RemoteCodex {
    private func options(_ params: Object) async throws -> Object {
        let models = RemoteModelOptions.models(home: home)
        var result: Object = ["models":models, "desktopOnly":true, "modelSwitch":false]
        let access = blocked(submitting: false)
        if let access { result["blockedReason"] = access }
        else if let issue = accountIssue?() {
            result["blockedReason"] = issue
            result["accountBlocked"] = true
        }
        if DesktopQuestionControl.sessionIssue != nil { result["sessionInactive"] = true }
        guard params["modelsOnly"] as? Bool == true, !models.isEmpty else { return result }
        let row = params["threadId"] == nil ? nil : try thread(params)
        if let row {
            if await monitor.timeline(row.id)?.open == true || DesktopProjects.selected(home: home) != row.id { return result }
        }
        let project = try? await projectName(params, row: row)
        let hasProject = row == nil && (params["cwd"] != nil || params["projectId"] != nil)
        if access == nil, operation == nil, let app = try? DesktopOwner.current()?.application(),
           var selection = DesktopQuestionControl.currentModel(app, home: home, models: models, thread: row?.id, project: project) {
            if hasProject && project == nil { selection["source"] = "desktop" }
            result["modelSwitch"] = app.isActive && !app.isHidden && selection["source"] as? String == "composer"
            result["selection"] = selection
        } else if row == nil {
            result["selection"] = RemoteModelOptions.recent(home: home, models: models)
        }
        return result
    }

    private func setModel(_ params: Object, owner: DesktopOwner, validate: () async throws -> Void) async throws -> Object {
        let models = RemoteModelOptions.models(home: home)
        guard let choice = try RemoteModelOptions.Choice(params, models: models) else {
            throw RemoteCodexError.detail("请选择模型")
        }
        let row = params["threadId"] == nil ? nil : try thread(params)
        let project = try await projectName(params, row: row)
        func current() async throws {
            if let row {
                guard let expected = params["lastTurnId"] as? String,
                      let latest = await monitor.timeline(row.id), latest.turn == expected,
                      !latest.open, index.queue(row.id).isEmpty else {
                    throw RemoteCodexError.detail("桌面任务已变化，请核对最新进度")
                }
            }
            try await validate()
        }
        try await current()
        let app = try owner.application()
        // Selecting on a phone must never navigate away from a different Mac draft.
        guard app.isActive, !app.isHidden,
              let composer = DesktopQuestionControl.matchingComposer(app, home: home, thread: row?.id, project: project) else {
            return ["deferred":true]
        }
        var selection = try await composer.switchModel(choice, models: models) {
            try await current()
            guard app.isActive else { throw RemoteCodexError.detail("Mac 已切换窗口，请重新核对模型") }
        }
        selection["source"] = "composer"
        return ["selection":selection]
    }

    private func projectName(_ params: Object, row: DesktopIndex.Thread?) async throws -> String? {
        if row == nil, params["cwd"] != nil || params["projectId"] != nil {
            let available = await monitor.projects()
            guard let value = available.newChatProject(id:params["projectId"] as? String, directory:params["cwd"] as? String) else {
                throw RemoteCodexError.detail("请重新选择项目")
            }
            return value.name
        }
        return nil
    }

    private func queueChanged(_ id:String) {
        versions[id] = nil
        emit(["event":"thread","threadId":id,"refresh":true])
    }

    func enqueue(_ params:Object, device:String, owner:DesktopOwner,
                 validate:() async throws -> Void) async throws -> Object {
        let id = try thread(params).id
        guard let client = params["clientMessageId"] as? String, UUID(uuidString:client) != nil,
              params["mode"] as? String == "follow", params["files"] == nil, params["tool"] == nil,
              params["plan"] as? Bool != true else { throw RemoteCodexError.detail("请更新手机端并重新选择内容") }
        let text = (params["text"] as? String ?? "").trimmingCharacters(in:.whitespacesAndNewlines)
        let files = (params["preparedFiles"] as? [RemoteUpload] ?? []).map(\.file)
        await follow([id])
        guard let turn = params["expectedTurnId"] as? String, (params["lastTurnId"] as? String ?? turn) == turn,
              let current = await monitor.timeline(id), current.open, current.turn == turn,
              current.questions.isEmpty, current.pauseReason == nil else {
            throw RemoteCodexError.detail("任务已变化，请核对后再跟随")
        }
        guard index.queue(id).isEmpty else { throw RemoteCodexError.detail("请先处理 Mac 队列中的消息") }
        try await validate()
        let token = try followUps.append(thread:id,turn:turn,owner:owner,account:accountIdentity?(),device:device,
                                         client:client,text:text,files:files)
        versions[id] = nil
        emit(["event":"thread","threadId":id,"refresh":true,"confirmedClientMessageId":client,"confirmedQueueToken":token])
        return ["threadId":id,"queued":token]
    }

    private func advanceQueue(_ snapshots:[String:DesktopTimeline], watched:Set<String>) async {
        for id in followUps.armedThreads.intersection(watched) {
            guard operation == nil else { return }
            guard let snapshot = snapshots[id], let turn = snapshot.turn, let first = followUps.items(id).first else {
                followUps.pause(id,"未找到原任务，请核对后手动发送")
                queueChanged(id)
                continue
            }
            if snapshot.open && snapshot.turn == followUps.waitingTurn(id) { continue }
            let owner = DesktopOwner.current()
            guard followUps.ready(id,timeline:snapshot,owner:owner,account:accountIdentity?(),
                                  desktopQueued:!index.queue(id).isEmpty), let owner else {
                if !followUps.armedThreads.contains(id) { queueChanged(id) }
                continue
            }
            let ticket = epoch
            operation = ticket
            defer { operation = nil }
            do {
                _ = try await submitQueued(id,device:first.device,token:first.token,turn:turn,
                                           steering:false,owner:owner,automatic:true) {
                    try Task.checkCancellation()
                    guard self.epoch == ticket, DesktopOwner.current() == owner,
                          self.followUps.waitingTurn(id) == turn else { throw RemoteCodexError.disconnected }
                    if let issue = self.blocked() { throw RemoteCodexError.detail(issue) }
                }
            } catch {
                if followUps.armedThreads.contains(id) { followUps.pause(id,error.localizedDescription) }
                queueChanged(id)
            }
            return
        }
    }

    private func submitQueued(_ id:String, device:String, token:String, turn:String, steering:Bool,
                              owner:DesktopOwner, automatic:Bool = false,
                              validate:() async throws -> Void) async throws -> Object {
        let identity = accountIdentity?()
        func current() async throws {
            try await validate()
            guard identity == accountIdentity?(), followUps.items(id).contains(where: { $0.token == token && $0.device == device }),
                  let snapshot = await monitor.timeline(id), snapshot.turn == turn, snapshot.open == steering,
                  !automatic || snapshot.state == "idle", snapshot.questions.isEmpty,
                  index.queue(id).isEmpty else { throw RemoteCodexError.detail("任务已变化，请核对发送队列") }
        }
        try await current()
        let entry = try followUps.claim(id,device:device,token:token)
        queueChanged(id)
        defer { queueChanged(id) }
        var params:Object = ["threadId":id,"clientMessageId":entry.client,"text":entry.text,"lastTurnId":turn,
                             "preparedFiles":entry.files.map(RemoteUpload.init(file:)), "mode":steering ? "steer" : "follow"]
        if steering { params["expectedTurnId"] = turn }
        do {
            let reply = try await compose(params,owner:owner,heldToken:token,validate:current)
            if let next = reply["turnId"] as? String {
                followUps.finish(entry,nextTurn:next)
                return reply
            }
            if reply["occupied"] as? Bool == true { throw RemoteCodexError.detail("任务已更新，请核对待发消息") }
            if let lookup = reply["lookup"] as? UUID {
                queuedReceipts[lookup] = entry
                let pending = steering ? "正在确认引导，请勿重复提交" : "正在确认发送，请勿重复提交"
                let message = reply["draftUnchanged"] as? Bool == true ? reply["unconfirmed"] as? String ?? pending : pending
                followUps.hold(entry,reason:message,state:.awaitingReceipt)
                return ["unconfirmed":message]
            }
            throw RemoteCodexError.unconfirmed(reply["unconfirmed"] as? String ?? "未收到回执，请核对原对话")
        } catch RemoteCodexError.unconfirmed(let reason) {
            followUps.hold(entry,reason:reason,state:.unconfirmed)
            return ["unconfirmed":reason]
        } catch {
            followUps.hold(entry,reason:error.localizedDescription,state:.notSubmitted)
            throw error
        }
    }

    private func compose(_ params: Object, owner: DesktopOwner, heldToken:String? = nil,
                         validate: () async throws -> Void) async throws -> Object {
        typealias Action = DesktopQuestionControl.Action
        let action: Action = params["mode"] as? String == "steer" ? .steer : .send
        let row = params["threadId"] == nil ? nil : try thread(params)
        let expected = params["expectedTurnId"] as? String
        let stale = RemoteCodexError.detail("桌面任务已变化，请核对最新进度")
        let files = (params["preparedFiles"] as? [RemoteUpload] ?? []).map(\.file)
        let text = (params["text"] as? String ?? "").trimmingCharacters(in:.whitespacesAndNewlines)
        guard params["files"] == nil, !text.isEmpty || !files.isEmpty,
              let client = params["clientMessageId"] as? String, UUID(uuidString: client) != nil else {
            throw RemoteCodexError.detail("请更新手机端并重新选择内容")
        }
        guard params["tool"] == nil, params["plan"] as? Bool != true else {
            throw RemoteCodexError.detail("请在 Mac 设置工具或计划模式后移除手机端标签")
        }
        let originalEpoch = epoch
        let project = try await projectName(params, row: row)
        let choice = action == .send ? try RemoteModelOptions.Choice(params, models: RemoteModelOptions.models(home: home)) : nil
        let prior: DesktopTimeline?
        if let row { prior = await monitor.timeline(row.id) } else { prior = nil }
        if let row, action == .send && heldToken == nil && !followUps.items(row.id).isEmpty {
            throw RemoteCodexError.detail("请先处理已有的待发消息")
        }
        if action != .send {
            guard expected != nil, expected == prior?.turn, prior?.open == true else { throw stale }
        } else if prior?.open == true || expected != nil { return ["occupied":true] }
        if let last = params["lastTurnId"] as? String, last != prior?.turn { throw stale }
        let queued = row.map { index.queue($0.id).map(\.token) } ?? []
        let existing = row == nil ? Set(index.rows("state_5.sqlite", "SELECT id FROM threads").compactMap(\.first)) : []
        var submittedAt: Int64?
        let previous = Set(prior?.items.compactMap { $0["type"] as? String == "userMessage" ? $0["id"] as? String : nil } ?? [])
        func current() async throws {
            try await validate()
            guard let row else {
                if project != nil, try await projectName(params, row:nil) != project { throw stale }
                return
            }
            guard index.file(row.id) != nil, let fresh = await monitor.timeline(row.id),
                  fresh.turn != nil, fresh.turn == prior?.turn, fresh.open == (action != .send),
                  !fresh.open || fresh.questions.isEmpty, index.queue(row.id).map(\.token) == queued,
                  action != .send || queued.isEmpty else { throw stale }
            if let reason = fresh.pauseReason { throw RemoteCodexError.detail(reason) }
        }
        try await current()
        let app = try owner.application()
        let composer = try await DesktopQuestionControl.select(app, home: home, thread: row, project: project, validate: current)
        try await current()
        try await composer.submit(action, text:text, files:files, choice:choice) {
            try await current()
            submittedAt = Int64(Date().timeIntervalSince1970 * 1000)
        }

        // From this point on there can only be observations, never a second action.
        let uncertain = "尚未核实桌面回执，请核对原对话，勿重复发送"
        guard let submittedAt, originalEpoch == epoch else { throw RemoteCodexError.unconfirmed(uncertain) }
        let proof = ReceiptProof(owner:owner, epoch:originalEpoch, client:client, action:action, thread:row?.id,
                                 directory:params["cwd"] as? String, projectID:params["projectId"] as? String, priorTurn:prior?.turn, previous:previous,
                                 existing:existing, since:submittedAt,
                                 digest:RemoteQueueEntry.digest(text), files:files)
        // Leave the desktop controls available for the next question. A slower
        // history write is reconciled by sendStatus using this same proof.
        for attempt in 0..<15 {
            // Draft restoration may have already taken longer than the local history write.
            if attempt > 0 {
                do { try await Task.sleep(for: .milliseconds(attempt < 5 ? 75 : 190)) }
                catch { throw RemoteCodexError.unconfirmed(uncertain) }
            }
            guard epoch == proof.epoch, DesktopOwner.current() == owner else { throw RemoteCodexError.unconfirmed(uncertain) }
            if let result = await receipt(proof) { return result }
        }
        guard epoch == proof.epoch, DesktopOwner.current() == owner, !Task.isCancelled else {
            throw RemoteCodexError.unconfirmed(uncertain)
        }
        let unchanged = desktopTasksEnabled && composer.stillContainsDraft(text, fileCount:files.count)
        let reason = unchanged ? "内容仍在 Mac 输入框，未确认提交。请先核对原对话，勿重复发送" : uncertain
        // The lookup token stays on this Mac, in the originating device's receipt cache.
        let token = UUID()
        pendingReceipts = pendingReceipts.filter { !$0.value.expired }
        if pendingReceipts.count >= 16, let oldest = pendingReceipts.min(by: { $0.value.since < $1.value.since }) {
            pendingReceipts[oldest.key] = nil
        }
        pendingReceipts[token] = proof
        return ["unconfirmed":reason, "lookup":token, "draftUnchanged":unchanged]
    }

    private struct ReceiptProof {
        let owner: DesktopOwner
        let epoch: UUID
        let client: String
        let action: DesktopQuestionControl.Action
        let thread: String?
        let directory: String?
        let projectID: String?
        let priorTurn: String?
        let previous: Set<String>
        let existing: Set<String>
        let since: Int64
        let digest: SHA256.Digest
        let files: [URL]
        let expires = ContinuousClock.now.advanced(by: .seconds(120))

        var expired: Bool { ContinuousClock.now >= expires }
        // Allow the index to catch up, but never attribute a much later repeat to this action.
        var through: Int64 { since + 45_000 }

        func matches(_ content: [Object]) -> Bool {
            RemoteQueueEntry.matches(content, digest:digest, files:files)
        }

        func accepts(_ key: String, turn: String) -> Bool {
            !key.isEmpty && !turn.isEmpty && !previous.contains(key) &&
                (action == .steer ? priorTurn == turn : priorTurn != turn)
        }
    }

    func recheckReceipt(_ token: UUID) async -> Object? {
        if let proof = pendingAnswers[token] {
            guard proof.expires > .now else { pendingAnswers[token] = nil; return nil }
            let result = await answerReceipt(proof, checkIndex: true)
            if result != nil { pendingAnswers[token] = nil }
            return result
        }
        guard let proof = pendingReceipts[token] else { return nil }
        guard !proof.expired, epoch == proof.epoch, DesktopOwner.current() == proof.owner else {
            pendingReceipts[token] = nil
            return nil
        }
        let result = await receipt(proof)
        if result != nil { pendingReceipts[token] = nil }
        return result
    }

    private func receipt(_ proof: ReceiptProof) async -> Object? {
        guard let id = proof.thread ?? DesktopProjects.selected(home:home), !proof.existing.contains(id),
              let file = index.file(id) else { return nil }
        if proof.thread == nil, proof.projectID != nil || proof.directory != nil {
            let available = await monitor.projects()
            guard let row = index.threads(id:id).first,
                  let intended = available.newChatProject(id:proof.projectID, directory:proof.directory),
                  available.project(id,id:row.project,directory:row.directory)?.id == intended.id else { return nil }
        }
        let records = index.userItems(id, rollout:file, since:proof.since, through:proof.through)
        var candidates = records.compactMap { record -> (String,String)? in
            guard proof.accepts(record[0], turn:record[1]),
                  let item = try? JSONSerialization.jsonObject(with:Data(record[2].utf8)) as? Object,
                  let content = item["content"] as? [Object], proof.matches(content) else { return nil }
            return (record[0],record[1])
        }
        if candidates.isEmpty, let fresh = await monitor.timeline(id), let turn = fresh.turn {
            candidates = fresh.items.compactMap { item in
                guard item["type"] as? String == "userMessage", item["desktopTurn"] as? String == turn,
                      let key = item["id"] as? String, proof.accepts(key, turn:turn),
                      let at = item["desktopTime"] as? Double,
                      (Double(proof.since)...Double(proof.through)).contains((at * 1000).rounded()),
                      let content = item["content"] as? [Object], proof.matches(content) else { return nil }
                return (key,turn)
            }
        }
        guard let (key,turn) = candidates.first, candidates.allSatisfy({ $0 == (key,turn) }),
              !Task.isCancelled, epoch == proof.epoch, DesktopOwner.current() == proof.owner,
              index.file(id) == file else { return nil }
        let keyPath = id + "/" + key
        if let other = confirmed[keyPath], other != proof.client { return nil }
        if confirmed.count >= 256 {
            confirmed.removeAll()
            latestReceipt.removeAll()
        }
        confirmed[keyPath] = proof.client
        latestReceipt[id] = proof.client
        versions[id] = nil
        emit(["event":"thread","threadId":id,"refresh":true,"confirmedClientMessageId":proof.client])
        return ["threadId":id, "turnId":turn]
    }

    private struct PendingAnswer {
        let thread: String
        let turn: String
        let epoch: UUID
        let expected: Content.AnswerProof
        let expires = Date().addingTimeInterval(120)
    }

    // A button press is not an acknowledgement. Check only the original question
    // and its answers, even if the active view has since changed.
    private func answerReceipt(_ proof: PendingAnswer, checkIndex: Bool) async -> Object? {
        let id = proof.thread
        let snapshot = await monitor.timeline(id)
        guard epoch == proof.epoch, !Task.isCancelled else { return nil }
        var items = snapshot?.items ?? []
        if !proof.expected.received(in:items) {
            guard checkIndex, let file = index.file(id) else { return nil }
            items += index.answerItems(id, rollout:file, turn:proof.turn)
            guard proof.expected.received(in:items) else { return nil }
        }
        let request = id + "/" + proof.expected.call
        cards[request] = nil
        versions[id] = nil
        let phase = state(snapshot)
        emit(["event":"thread","threadId":id,"resolved":request,"state":phase,"refresh":true])
        return ["threadId":id,"requestId":request,"state":phase]
    }

    private func control(_ method: String, _ row: DesktopIndex.Thread, _ params: Object, owner: DesktopOwner,
                         validate: () async throws -> Void) async throws -> Object {
        let id = row.id
        let issue = RemoteCodexError.detail("任务已变化，请核对 Mac 上的原对话")
        guard let before = await monitor.timeline(id), let turn = before.turn else { throw issue }
        let request = params["requestId"] as? String ?? ""
        let card = cards[request]
        switch method {
        case "answer": guard before.open, card?.thread == id, card?.turn == turn else { throw issue }
        case "stop": guard before.open, params["turnId"] as? String == turn else { throw issue }
        case "continueTask":
            guard !before.open, ["paused","failed"].contains(before.state), params["expectedTurnId"] as? String == turn,
                  index.queue(id).isEmpty else { throw issue }
        case "queued":
            guard params["action"] as? String == "steer" else { throw RemoteCodexError.detail("请在 Mac 管理待发消息") }
            guard before.open, before.questions.isEmpty, params["expectedTurnId"] as? String == turn else { throw issue }
        default: throw issue
        }

        func current() async throws {
            try await validate()
            guard index.file(id) != nil, let fresh = await monitor.timeline(id), fresh.turn == turn, fresh.open == before.open else { throw issue }
            if method != "stop", let reason = fresh.pauseReason { throw RemoteCodexError.detail(reason) }
            if method == "answer" {
                guard let card, fresh.questions.contains(card.call), cards[request]?.turn == turn else { throw issue }
            }
            if method == "continueTask" && (fresh.state != before.state || !index.queue(id).isEmpty) { throw issue }
            if method == "queued" && !fresh.questions.isEmpty { throw issue }
        }
        func selected() async throws {
            try await current()
            guard DesktopProjects.selected(home: home) == id else { throw issue }
        }
        let app = try owner.application()
        try await DesktopQuestionControl.navigate(app, home:home, thread:row, project:nil, validate:current)
        try await selected()
        switch method {
        case "answer":
            guard let card, let answers = params["answers"] as? [String:[String]] else { throw issue }
            let replies = try Content.replies(questions:card.questions, answers:answers)
            let proof = PendingAnswer(thread:id, turn:turn, epoch:epoch, expected:.init(replies, call:card.call))
            if let result = await answerReceipt(proof, checkIndex:true) { return result }
            var reason = "Mac 尚未确认回答，已保留你的选择和输入"
            do {
                try await DesktopQuestionControl.submit(app, home:home, thread:id, replies:replies, validate:selected)
            } catch RemoteCodexError.unconfirmed(let message) {
                reason = message
            } catch {
                if let result = await answerReceipt(proof, checkIndex:true) { return result }
                throw error
            }
            for attempt in 0..<16 {
                if let result = await answerReceipt(proof, checkIndex:attempt % 3 == 0) { return result }
                try await Task.sleep(for:.milliseconds(attempt < 5 ? 80 : 160))
            }
            guard epoch == proof.epoch else { throw RemoteCodexError.disconnected }
            pendingAnswers = pendingAnswers.filter { $0.value.expires > .now }
            if pendingAnswers.count >= 16, let first = pendingAnswers.min(by: { $0.value.expires < $1.value.expires }) {
                pendingAnswers[first.key] = nil
            }
            let key = UUID()
            pendingAnswers[key] = proof
            return ["unconfirmed":reason, "lookup":key]
        case "queued":
            let queue = index.queue(id)
            guard let token = params["token"] as? String, let entry = queue.first(where: { $0.token == token }) else { throw issue }
            let position = try entry.position(in: queue)
            let previous = Set(before.items.compactMap { $0["id"] as? String })
            try await DesktopQuestionControl.steer(app, thread:id, text:entry.previewText, hasAttachment:entry.hasImage, queuePosition:position) {
                try await selected()
                guard try entry.position(in:self.index.queue(id)) == position else { throw issue }
            }
            for _ in 0..<50 {
                try await Task.sleep(for:.milliseconds(180))
                if let snapshot = await monitor.timeline(id), snapshot.turn == turn,
                   !index.queue(id).contains(where: { $0.token == token }),
                   entry.confirmed(in:snapshot.items, after:previous, allowText:true) {
                    return ["threadId":id,"turnId":turn]
                }
            }
        case "stop":
            try await DesktopQuestionControl.stop(app, thread:id, validate:selected)
            for _ in 0..<36 {
                try await Task.sleep(for:.milliseconds(160))
                if let snapshot = await monitor.timeline(id), snapshot.turn == turn && !snapshot.open { return [:] }
            }
        case "continueTask":
            let deadline = ContinuousClock.now + .seconds(6)
            while true {
                try await selected()
                if await pressResume?(app,id,{ (try? await selected()) != nil }) == true { break }
                guard ContinuousClock.now < deadline else { throw RemoteCodexError.detail("Mac 原对话没有可用的 ▶︎ 继续按钮") }
                try await Task.sleep(for:.milliseconds(200))
            }
            for _ in 0..<80 {
                try await Task.sleep(for:.milliseconds(150))
                try await validate()
                if let snapshot = await monitor.timeline(id), let next = snapshot.turn, next != turn {
                    guard snapshot.nativeResume, snapshot.startedAt != nil else { throw issue }
                    guard snapshot.open || snapshot.state == "idle" else {
                        throw RemoteCodexError.detail(snapshot.failureMessage ?? "原任务已再次暂停，请查看原对话")
                    }
                    return ["threadId":id,"turnId":next,"continued":true]
                }
            }
        default: throw issue
        }
        throw RemoteCodexError.detail("尚未核实桌面操作，请查看原对话")
    }
}
