import AppKit
import ApplicationServices
import Combine
import Foundation

struct RemotePairing: Codable {
    let host: String
    let token: String
    let key: Data

    static func address(_ host: String, token: String) throws -> String {
        try RelayConfiguration(host: host, token: token).host
    }

    init(host: String, token: String = "", key: Data = RemoteWire.generate()) throws {
        let config = try RelayConfiguration(host:host,token:token)
        self.host = config.host
        self.token = config.token
        self.key = key
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy:CodingKeys.self)
        try self.init(host:values.decode(String.self,forKey:.host),
                      token:values.decodeIfPresent(String.self,forKey:.token) ?? "",
                      key:values.decode(Data.self,forKey:.key))
    }
}

@MainActor
final class RemoteControl {
    private unowned let model: AppModel
    private let defaults: UserDefaults
    private let store: RemotePairingStore
    private let open: (RemoteConnection, URL, RemotePairing) -> Void
    private let devicesKey = "remotePairedDevices"
    private let legacyID = "paired-device"
    private var links = [String: RemoteConnection]()
    private var answering = Set<String>()
    private let uploads = RemoteUploads()
    private var removals = AccountRemovalConfirmations()
    private lazy var handoff = RemoteHandoff { [weak self] id in
        self?.links[id]?.send(["event": "handoff"])
    }
    private let relayFile: URL
    private var relayToken: String?
    private lazy var codex = RemoteCodex { [weak self] event in self?.broadcast(event) }
    private var pending: (id: String, originalHost: String, link: String?)?
    private var watchPairing: (session: WatchPairing, token: String)?
    private var expiry: Task<Void, Never>?
    private var idleCodex: Task<Void, Never>?
    private var listeners = Set<AnyCancellable>()
    var onChange: () -> Void = {}
    var hasStandaloneWork: Bool { codex.hasStandaloneWork }

    func prepareSwitch() {
        codex.stop()
    }

    private(set) var state = RemoteSettingsState() { didSet { onChange() } }

    init(model: AppModel, defaults: UserDefaults, store: RemotePairingStore = .local(),
         relayFile: URL = RelayConfiguration.localFile,
         open: @escaping @MainActor (RemoteConnection, URL, RemotePairing) -> Void = { link, url, device in
             link.connect(url, secret: device.key, token: device.token)
         }) {
        self.model = model
        self.defaults = defaults
        self.store = store
        self.open = open
        self.relayFile = relayFile
        if let saved = defaults.string(forKey: "remoteRelayHost"),
           let address = try? RemotePairing.address(saved, token: "") { state.host = address }
        if FileManager.default.fileExists(atPath: relayFile.path) {
            do {
                let config = try RelayConfiguration.read(relayFile, automatic: true)
                state.hasRelayFile = true
                if state.host.isEmpty { state.host = config.host }
            } catch {
                if state.host.isEmpty { state.status = error.localizedDescription }
            }
        }
        if state.host.isEmpty, defaults.data(forKey: devicesKey) == nil, !defaults.bool(forKey: "remoteDevicePaired") {
            state.host = RelayConfiguration.defaultHost
        }
        state.desktopAnswersEnabled = defaults.bool(forKey: "remoteDesktopAnswers")
        codex.desktopAnswersEnabled = state.desktopAnswersEnabled
        state.desktopTasksEnabled = defaults.bool(forKey: "remoteDesktopTasks")
        codex.desktopTasksEnabled = state.desktopTasksEnabled
        codex.accountIdentity = { [weak model] in model?.currentSlot }
        codex.accountIssue = { [weak model] in model?.remoteAccountIssue }
        codex.pressResume = { application, thread, verify in
            guard let process = try? DesktopProcess.current(pid: application.processIdentifier) else { return false }
            return await DesktopResumeControl.press(in: process, threadID: thread, stillSelected: verify)
        }
        model.$isSwitching.removeDuplicates().sink { [weak self] switching in
            guard let self, switching, self.state.paired else { return }
            self.prepareSwitch()
        }.store(in: &listeners)
        model.objectWillChange.debounce(for: .milliseconds(140), scheduler: RunLoop.main).sink { [weak self] _ in
            self?.broadcast(["event": "accounts"])
        }.store(in: &listeners)
    }

    // The workspace runs in a helper. Only the process that presses controls can report its access.
    func settingsState(trusted: () -> Bool = { AXIsProcessTrusted() }) -> RemoteSettingsState {
        var current = state
        current.accessibilityTrusted = trusted()
        return current
    }

    func setDesktopTasks(_ enabled: Bool) {
        defaults.set(enabled, forKey: "remoteDesktopTasks")
        codex.desktopTasksEnabled = enabled
        state.desktopTasksEnabled = enabled
    }

    func setDesktopAnswers(_ enabled: Bool) {
        defaults.set(enabled, forKey: "remoteDesktopAnswers")
        codex.desktopAnswersEnabled = enabled
        state.desktopAnswersEnabled = enabled
    }

    private func broadcast(_ message: [String: Any]) {
        for device in state.devices {
            if device.isWatch == true {
                if device.online { links[device.id]?.send(["event": "watch.changed"]) }
            } else { links[device.id]?.send(message) }
        }
    }

    private func persist() {
        let records = state.devices.map {
            RemoteDeviceState(id: $0.id, name: $0.name, renamed: $0.renamed, lastSeen: $0.lastSeen, isWatch: $0.isWatch)
        }
        defaults.set(try? JSONEncoder().encode(records), forKey: devicesKey)
        defaults.set(records.contains { $0.id == legacyID }, forKey: "remoteDevicePaired")
    }

    func restore() {
        guard links.isEmpty else { return }
        defer { if state.host.isEmpty { state.host = RelayConfiguration.defaultHost } }
        if let data = defaults.data(forKey: devicesKey) {
            guard let list = try? JSONDecoder().decode([RemoteDeviceState].self, from: data) else {
                state.status = "配对记录无法读取"
                return
            }
            state.devices = list
        } else if defaults.bool(forKey: "remoteDevicePaired") {
            state.devices = [RemoteDeviceState(id: legacyID, name: "手机")]
            persist()
        }
        for index in state.devices.indices {
            let id = state.devices[index].id
            state.devices[index].online = false
            do {
                guard let paired = try store.read(id) else {
                    state.devices[index].needsPairing = true
                    state.devices[index].status = "需要重新配对"
                    continue
                }
                guard state.host.isEmpty || paired.host == state.host else { throw RemoteFailure.invalid }
                state.host = paired.host
                relayToken = paired.token
                state.devices[index].needsPairing = nil
                state.devices[index].status = "正在连接中继…"
                codex.followUps.connect(id,key:paired.key)
                try start(id, paired)
            } catch {
                state.devices[index].needsPairing = true
                state.devices[index].status = "本机配对记录不可用"
            }
        }
    }

    private func index(_ id: String) -> Int? {
        state.devices.firstIndex { $0.id == id }
    }

    private func start(_ id: String, _ device: RemotePairing) throws {
        guard let url = URL(string: "wss://\(device.host)/ws") else { throw RemoteFailure.invalid }
        let link = RemoteConnection()
        links[id] = link
        link.status = { [weak self, weak link] status in
            guard let self, let link, self.links[id] === link else { return }
            if self.pending?.id == id { self.state.status = status == "离线" ? (self.watchPairing == nil ? "等待扫码" : "等待手表连接") : status }
            else if let i = self.index(id) { self.state.devices[i].status = status }
        }
        link.onRelayReady = { [weak self, weak link] in
            guard let self, let link, self.links[id] === link, let pending = self.pending,
                  pending.id == id, pending.link != nil, self.state.connectingRelay else { return }
            self.state.pairingURL = pending.link
            self.state.connectingRelay = false
            self.expire(id, after: .seconds(300), message: "配对码已过期")
        }
        link.onRelayRejected = { [weak self, weak link] reason in
            guard let self, let link, self.links[id] === link else { return }
            if self.pending?.id == id {
                self.revoke(nil)
                self.state.status = reason
            } else if let i = self.index(id) {
                self.links[id] = nil
                self.state.devices[i].status = reason
                self.state.devices[i].needsPairing = true
                if !self.state.relayLocked { self.relayToken = nil }
            }
        }
        link.onAuthenticated = { [weak self, weak link] in
            guard let self, let link, self.links[id] === link else { throw RemoteFailure.invalid }
            try self.authenticated(id, device)
        }
        link.onDisconnect = { [weak self, weak link] in
            guard let self, let link, self.links[id] === link, let i = self.index(id) else { return }
            self.state.devices[i].online = false
            self.removals.cancel(id)
            self.state.devices[i].lastSeen = Date()
            self.persist()
            self.releaseIfIdle(reconnecting: true)
        }
        link.onRecheck = { [weak self, weak link] token in
            guard let self, let link, self.links[id] === link, let i = self.index(id),
                  self.state.devices[i].online, !self.model.isSwitching else { return nil }
            return await self.codex.recheckReceipt(token)
        }
        link.onRequest = { [weak self, weak link] request in
            guard let self, let link, self.links[id] === link, let i = self.index(id),
                  self.state.devices[i].online else { throw RemoteFailure.invalid }
            if self.state.devices[i].isWatch == true {
                try WatchOverview.authorize(request)
            }
            switch request["method"] as? String {
            case "device":
                guard let name = (request["params"] as? [String: Any])?["name"] as? String else {
                    throw RemoteFailure.invalid
                }
                self.rename(id, name: name, manual: false)
                return ["id": id, "name": self.state.devices[i].name]
            case "unlink":
                guard let reply = request["id"] as? String else { throw RemoteFailure.invalid }
                self.revoke(id, replyTo: reply)
                return [:]
            default: return try await self.handle(request, device: id)
            }
        }
        open(link, url, device)
    }

    // Only the main app can resolve the provisioned file outside the settings sandbox.
    func revealRelayFile(_ reveal: (URL) -> Void = { NSWorkspace.shared.activateFileViewerSelecting([$0]) }) {
        guard state.hasRelayFile, !state.pairing else { return }
        do {
            _ = try RelayConfiguration.read(relayFile, automatic: true)
            reveal(relayFile)
        } catch {
            state.hasRelayFile = false
            state.status = error.localizedDescription
        }
    }

    private func expire(_ id: String, after duration: Duration, message: String) {
        expiry?.cancel()
        expiry = Task { [weak self] in
            do { try await Task.sleep(for: duration) } catch { return }
            guard let self, self.pending?.id == id else { return }
            self.revoke(nil)
            self.state.status = message
        }
    }

    private func credential(host: String, token: String) -> String {
        if !token.isEmpty { return token }
        if state.relayLocked, let relayToken { return relayToken }
        if let config = try? RelayConfiguration.read(relayFile, automatic: true), config.host == host { return config.token }
        return ""
    }

    func pairWatch(host: String, token: String, code: String) {
        guard pending == nil else { return }
        do {
            let address = try RemotePairing.address(state.relayLocked ? state.host : host, token: token)
            let access = try RelayConfiguration(host: address, token: credential(host: address, token: token)).token
            guard let url = URL(string: "wss://\(address)/ws") else { throw RemoteFailure.invalid }
            let enrollment = try WatchPairing(url: url, token: access, code: code)
            let id = UUID().uuidString
            pending = (id, state.host, nil)
            watchPairing = (enrollment, access)
            state.host = address
            state.connectingRelay = true
            state.status = "正在连接手表…"
            expire(id, after: .seconds(20), message: "未收到手表响应，请核对配对码")
            Task { [weak self] in
                do {
                    let digits = try await enrollment.request { [weak self] in
                        self?.watchFailed(id, reason: "手表已断开，请使用新的配对码")
                    }
                    guard let self, self.pending?.id == id else { return }
                    self.state.watchCheck = digits
                    self.state.status = "等待核对"
                    self.expire(id, after: .seconds(120), message: "核对已超时，请重新配对")
                } catch {
                    self?.watchFailed(id, reason: (error as? RemoteFailure)?.errorDescription ?? "手表连接失败，请检查中继地址和配对码")
                }
            }
        } catch { state.status = error.localizedDescription }
    }

    private func watchFailed(_ id: String, reason: String) {
        guard pending?.id == id else { return }
        revoke(nil)
        state.status = reason
    }

    func approveWatch(_ digits: String) {
        guard let pending, let watchPairing, state.watchCheck == digits else { return }
        state.watchCheck = nil
        state.status = "正在验证手表…"
        expire(pending.id, after: .seconds(45), message: "手表验证超时，请重新配对")
        Task { [weak self] in
            do {
                let key = try await watchPairing.session.approve(digits)
                guard let self, self.pending?.id == pending.id else { return }
                let device = try RemotePairing(host: self.state.host, token: watchPairing.token, key: key)
                try self.start(pending.id, device)
            } catch { self?.watchFailed(pending.id, reason: "验证失败，请在手表上重新配对") }
        }
    }

    func pair(host: String, token: String, replacing previous: String? = nil) {
        guard pending == nil else { return }
        if let previous {
            guard let i = index(previous), !state.devices[i].online, state.devices[i].isWatch != true else { return }
        }
        do {
            let address = try RemotePairing.address(state.relayLocked ? state.host : host, token: token)
            if previous != nil && !state.host.isEmpty && address != state.host {
                throw RemoteFailure.message("重新配对请使用原中继，切换中继请添加新设备")
            }
            let new = try RemotePairing(host: address, token: credential(host: address, token: token))
            let id = UUID().uuidString
            let fragment = new.key.map { String(format: "%02x", $0) }.joined()
            let action = previous == nil ? "pair" : "relink"
            pending = (id, state.host, "https://\(new.host)/#\(action)=" + fragment)
            state.connectingRelay = true
            state.pairingDevice = previous
            state.host = new.host
            state.status = "正在连接中继…"
            expire(id, after: .seconds(15), message: "无法连接中继，请检查地址和网络")
            try start(id, new)
        } catch {
            revoke(nil)
            state.status = error.localizedDescription
        }
    }

    private func authenticated(_ id: String, _ device: RemotePairing) throws {
        if state.pairingDevice == id { revoke(nil) }
        if pending?.id == id {
            let previous = state.pairingDevice
            do {
                try store.save(id, device)
                if let previous, index(previous) != nil {
                    do { try codex.followUps.relink(previous,to:id,key:device.key) }
                    catch { _ = store.erase(id); throw error }
                }
            } catch {
                revoke(nil)
                state.status = error.localizedDescription
                throw error
            }
            let isWatch = watchPairing != nil
            watchPairing?.session.cancel()
            watchPairing = nil
            relayToken = device.token
            defaults.set(device.host, forKey: "remoteRelayHost")
            expiry?.cancel()
            pending = nil
            state.connectingRelay = false
            state.pairingURL = nil
            state.status = ""
            state.pairingDevice = nil
            if let previous, let i = index(previous) {
                let old = state.devices[i]
                handoff.remove(previous)
                removals.cancel(previous)
                links.removeValue(forKey: previous)?.stop()
                Task { [uploads] in await uploads.release(previous) }
                state.devices[i] = RemoteDeviceState(id: id, name: old.name, renamed: old.renamed, lastSeen: old.lastSeen)
                if !store.erase(previous) { state.status = "已换码，旧文件未清除" }
            } else if isWatch {
                state.devices.append(RemoteDeviceState(id: id, name: "手表 " + id.prefix(4), isWatch: true))
            } else {
                state.devices.append(RemoteDeviceState(id: id, name: "设备 \(id.prefix(4))"))
            }
        }
        guard let i = index(id) else { throw RemoteFailure.invalid }
        idleCodex?.cancel()
        codex.followUps.connect(id,key:device.key)
        state.devices[i].online = true
        state.devices[i].lastSeen = Date()
        persist()
    }

    func rename(_ id: String, name: String, manual: Bool = true) {
        guard let i = index(id), manual || !state.devices[i].renamed else { return }
        let clean = String(name.unicodeScalars.prefix(100)).components(separatedBy: .controlCharacters).joined(separator: " ")
        let base = String(clean.trimmingCharacters(in: .whitespacesAndNewlines).prefix(48))
        guard !base.isEmpty else { return }
        let names = Set(state.devices.filter { $0.id != id }.map(\.name))
        var label = base
        var suffix = 2
        while names.contains(label) {
            label = "\(base) (\(suffix))"
            suffix += 1
        }
        guard state.devices[i].name != label || state.devices[i].renamed != manual else { return }
        state.devices[i].name = label
        state.devices[i].renamed = manual
        persist()
    }

    func revoke(_ id: String?, replyTo: String? = nil) {
        guard let id else {
            guard let pending else { return }
            expiry?.cancel()
            watchPairing?.session.cancel()
            watchPairing = nil
            state.watchCheck = nil
            self.pending = nil
            state.pairingDevice = nil
            links.removeValue(forKey: pending.id)?.stop()
            state.connectingRelay = false
            state.pairingURL = nil
            state.host = pending.originalHost
            state.status = ""
            return
        }
        guard let i = index(id) else { return }
        if state.pairingDevice == id { revoke(nil) }
        handoff.remove(id)
        removals.cancel(id)
        codex.followUps.remove(id)
        links.removeValue(forKey: id)?.revoke(replyTo: replyTo)
        Task { [uploads] in await uploads.release(id) }
        state.devices.remove(at: i)
        if !state.paired { relayToken = nil }
        persist()
        releaseIfIdle(reconnecting: false)
        if !store.erase(id) { state.status = "已断开，本机配对文件未清除" }
    }

    private func releaseIfIdle(reconnecting: Bool) {
        guard !state.devices.contains(where: \.online) else { return }
        idleCodex?.cancel()
        if !reconnecting {
            codex.stop()
            return
        }
        idleCodex = Task { [weak self] in
            try? await Task.sleep(for: .seconds(45))
            while !Task.isCancelled, let self, self.codex.hasPendingFollows {
                try? await Task.sleep(for:.seconds(10))
            }
            if !Task.isCancelled { self?.codex.stop() }
        }
    }

    func shutdown() {
        handoff.clear()
        removals.removeAll()
        revoke(nil)
        links.values.forEach { $0.stop() }
        links.removeAll()
        relayToken = nil
        idleCodex?.cancel()
        codex.stop()
    }

    private func usage(revision: String?) async -> [String: Any] {
        let dashboard = model.makeUsageDashboard()
        let reading = await dashboard.sampleLocal()
        let reports = dashboard.cachedReports(for: model.usageTargets)
        let local = reading.isAvailable && Calendar.current.isDateInToday(reading.dayStart) ? reading.tokens : nil
        var key = Hasher()
        key.combine(reading.dayStart)
        key.combine(local)
        key.combine(dashboard.loading)
        for slot in model.slots {
            key.combine(slot.id)
            key.combine(reports[slot.id]?.fetchedAt)
        }
        let current = String(key.finalize())
        if revision == current { return ["unchanged": true] }
        var result: [String: Any] = ["revision": current, "loading": dashboard.loading,
            "series": model.slots.map { slot -> [String: Any] in
                ["id": slot.id, "daily": reports[slot.id]?.daily ?? [:]]
            }]
        result["localToday"] = local
        return result
    }

    private func accounts() -> [String: Any] {
        let now = Date()
        let preferences = WorkspaceSettingsPreferences(defaults: defaults)
        let period = QuotaPeriod(rawValue: preferences.quotaPeriod) ?? .automatic
        let status = ActivityIndicator.resolve(DesktopActivity(), accounts: model.slots, current: model.currentSlot,
                                               switching: model.isSwitching, now: now)
        let rows = model.slots.map { slot -> [String: Any] in
            var quotas = [String: Any]()
            for (name, period) in [("5h", QuotaPeriod.fiveHours), ("7d", .week), ("month", .month)] {
                if let q = slot.quota(for: period) {
                    var item: [String: Any] = ["remaining": q.remaining]
                    item["resetAt"] = q.reset?.timeIntervalSince1970
                    quotas[name] = item
                }
            }
            var account: [String: Any] = [
                "id": slot.id, "name": slot.displayName(hideAddress: defaults.bool(forKey: "hideAccountAddresses"), abbreviate: true),
                "plan": slot.planLabel, "current": model.currentSlot == slot.id,
                "authorized": slot.hasAuthorization && slot.state != .expired,
                "authorizationExpired": slot.authorizationExpired,
                "recommended": model.recommendation?.accountID == slot.id, "quotas": quotas
            ]
            account["expiresAt"] = slot.subscriptionExpiresAt?.timeIntervalSince1970
            if let quota = slot.quota(for: period) {
                var summary: [String: Any] = ["label": quota.window, "remaining": quota.remaining]
                summary["resetAt"] = quota.reset?.timeIntervalSince1970
                account["displayQuota"] = summary
            }
            account["billingDay"] = slot.subscriptionDay
            if slot.subscriptionIsRenewal { account["renews"] = true }
            if slot.subscriptionPending {
                account["billingPending"] = true
                account["billingStatus"] = slot.billingState.rawValue
                account["billingMessage"] = slot.billingState.message
            }
            if let credits = slot.resetCredits, let readAt = slot.resetCreditsReadAt,
               now.timeIntervalSince(readAt) <= 300 {
                var available: [String: Any] = [
                    "count": credits.count(at: now), "validUntil": readAt.timeIntervalSince1970 + 300
                ]
                available["nextExpiry"] = credits.nextExpiry(after: now)?.timeIntervalSince1970
                account["resetCredits"] = available
            }
            return account
        }
        var result: [String: Any] = [
            "desktopOnly": true, "sessionUsage": true, "accountActions": true, "accountRemoval": true, "accounts": rows, "busy": model.busy,
            "refreshing": model.refreshing, "progress": model.switchProgress,
            "accountStatus": ["title": status.title, "kind": status.kind.rawValue],
            "currentFirst": preferences.currentAccountFirst,
            "autoSwitch": defaults.bool(forKey: "switchOnQuotaStop"),
            "resumeEnabled": defaults.bool(forKey: "resumeAfterSwitch"),
            "host": Host.current().localizedName ?? "Mac"
        ]
        result["notice"] = model.notice
        if model.removalNotice != nil { result["removalNotice"] = "有账号数据未能清理，请在 Mac 查看详情" }
        return result
    }

    private func watchOverview(_ args: [String: Any], device: String) async -> [String: Any] {
        typealias Object = [String: Any]
        let data = accounts()
        var result: Object = [
            "host": data["host"] ?? "Mac",
            "accounts": WatchOverview.accounts(data["accounts"] as? [Object] ?? []),
            "threads": [Object]()
        ]
        if model.isSwitching { result["issue"] = "正在切换账号"; return result }
        do {
            let page = try await codex.handle(["method":"threads","params":["watch":true]], device:device)
            var rows = (page["threads"] as? [Object] ?? []).map { row in
                row.filter { ["id","title","project","state","startedAt","durationMs","updatedAt","modelBusy"].contains($0.key) }
            }
            result["threads"] = rows
            let selected = args["threadId"] as? String
            if let id = WatchOverview.task(rows, selected:selected) {
                let query: Object = ["threadId":id, "watch":true]
                let detail = try await codex.handle(["method":"thread","params":query], device:device)
                let history = WatchOverview.history(detail)
                if let i = rows.firstIndex(where: { $0["id"] as? String == id }) {
                    rows[i]["state"] = history["state"]
                }
                result["threadId"] = id
                result["history"] = history
                result["threads"] = rows
                if let selected, selected != id { result["issue"] = "原对话不在最近列表中" }
            }
        } catch { result["issue"] = error.localizedDescription }
        if args["speed"] as? Bool == true {
            let dashboard = model.makeUsageDashboard()
            result["speed"] = WatchOverview.speed(await dashboard.sampleSpeed())
        }
        return result
    }

    private func handle(_ request: [String: Any], device: String) async throws -> [String: Any] {
        guard let method = request["method"] as? String, let args = request["params"] as? [String: Any] else {
            throw RemoteFailure.invalid
        }
        switch method {
        case "watch.handoff", "handoff.current", "handoff.consume":
            return try handoff.handle(method, args, device: device, devices: state.devices,
                                      account: model.removalTarget, thread: codex.handoffThread)
        case "watch.overview":
            guard let i = index(device), state.devices[i].isWatch == true else { throw RemoteFailure.invalid }
            return await watchOverview(args, device: device)
        case "uploadBegin":
            guard let name = args["name"] as? String, let size = args["size"] as? Int else { throw RemoteFailure.invalid }
            return ["upload": try await uploads.begin(device: device, name: name, size: size)]
        case "uploadOffset":
            guard let key = args["upload"] as? String else { throw RemoteFailure.invalid }
            return ["offset": await uploads.offset(key, device: device) ?? -1]
        case "uploadChunk":
            guard let key = args["upload"] as? String, let offset = args["offset"] as? Int,
                  let data = args["data"] as? String else { throw RemoteFailure.invalid }
            return ["offset": try await uploads.append(key, device: device, offset: offset, data: data)]
        case "accessibility":
            return ["trusted":AXIsProcessTrusted(), "sessionActive":DesktopQuestionControl.sessionIssue == nil]
        case "accounts": return accounts()
        case "thread" where args["watch"] as? Bool == true:
            guard !model.isSwitching else { throw RemoteFailure.message("正在切换账号") }
            return WatchOverview.history(try await codex.handle(request, device: device))
        case "prepareAccountRemoval", "removeAccount":
            guard !model.busy, !model.updater.state.installing else { throw RemoteFailure.message("Mac 正在处理其他操作") }
            guard let id = args["account"] as? Int, let target = model.removalTarget(id),
                  let slot = model.slots.first(where: { $0.id == id }) else {
                throw RemoteFailure.message("账号列表已变化，请重新选择")
            }
            if method == "prepareAccountRemoval" {
                let confirmation = removals.prepare(target, device: device)
                let hidden = defaults.bool(forKey: "hideAccountAddresses")
                let name = slot.displayName(hideAddress: hidden, abbreviate: true)
                return ["confirmation": confirmation, "account": id, "current": target.current,
                        "name": name == "账号 " + slot.number ? name : name + " · 账号 " + slot.number]
            }
            guard let confirmation = args["confirmation"] as? String,
                  removals.consume(confirmation, target: target, device: device) else {
                throw RemoteFailure.message("删除确认已失效，请重新核对账号")
            }
            model.removeAccount(id)
            guard model.removalTarget(id) == nil else { throw RemoteFailure.message("删除失败，请在 Mac 核对账号") }
            return accounts()
        case "refresh":
            guard !model.busy else { throw RemoteFailure.message("Mac 正在处理账号操作，请稍后刷新") }
            if !model.refreshing { model.refresh() }
            guard model.refreshing else { throw RemoteFailure.message(model.notice ?? "请在 Mac 核对账号状态") }
            return accounts()
        case "settings":
            guard let automatic = args["autoSwitch"] as? Bool else { throw RemoteFailure.invalid }
            defaults.set(automatic, forKey: "switchOnQuotaStop")
            model.updateQuotaWatcher()
            onChange()
            broadcast(["event": "accounts"])
            return accounts()
        case "switch":
            guard let id = args["account"] as? Int, let mode = args["mode"] as? String,
                  ["wait", "now", "resume"].contains(mode) else { throw RemoteFailure.invalid }
            guard !model.busy else { throw RemoteFailure.message("Mac 正在处理账号操作") }
            guard model.currentSlot != id else { return accounts() }
            guard let target = model.slots.first(where: { $0.id == id }),
                  target.hasAuthorization, target.state != .expired else {
                throw RemoteFailure.message("请在 Mac 重新授权目标账号")
            }
            if mode == "resume" && !defaults.bool(forKey: "resumeAfterSwitch") {
                throw RemoteFailure.message("请先在 Mac 开启切换后继续任务")
            }
            model.switchAccount(id, waitForTask: mode == "wait", allowResume: mode == "resume")
            guard model.isSwitching else { throw RemoteFailure.message(model.notice ?? "未开始切换，请检查 Mac") }
            return accounts()
        case "usage": return await usage(revision: args["revision"] as? String)
        case "sessionUsage":
            let meter = model.makeUsageDashboard().sessionMeter
            guard let data = try await meter.encodedUpdate(since: args["revision"] as? String,
                                                           incremental: args["incremental"] as? Bool == true)
            else { return ["unchanged": true] }
            guard data.count < 15 << 20 else { throw RemoteFailure.message("会话记录过多，请在 Mac 仪表盘查看") }
            return try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
        case "speed":
            let dashboard = model.makeUsageDashboard()
            let reading = await dashboard.sampleSpeed()
            if args["revision"] as? String == dashboard.speedRevision {
                return ["unchanged": true]
            }
            let data = try JSONEncoder().encode(reading)
            var result = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
            result["revision"] = dashboard.speedRevision
            return result
        case "projects", "createProject", "threads", "thread", "threadActions", "options", "setModel", "servers", "goal", "send", "enqueue", "queued", "stop", "answer", "resource", "continueTask":
            guard !model.isSwitching else {
                throw RemoteFailure.message("正在切换账号")
            }
            if ["send","enqueue"].contains(method) {
                let tokens = args["uploads"] as? [String] ?? []
                var prepared = args
                prepared["preparedFiles"] = try await uploads.resolve(tokens, device: device)
                guard index(device) != nil, !model.isSwitching else { throw RemoteFailure.invalid }
                return try await codex.handle(["method":method, "params":prepared],device:device)
            }
            if method == "answer", let prompt = args["requestId"] as? String {
                guard answering.insert(prompt).inserted else {
                    throw RemoteFailure.message("其他设备正在提交回答")
                }
                defer { answering.remove(prompt) }
                return try await codex.handle(request,device:device)
            }
            return try await codex.handle(request,device:device)
        default: throw RemoteFailure.message("不支持此操作")
        }
    }
}
