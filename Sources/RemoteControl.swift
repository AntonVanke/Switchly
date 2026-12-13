import AppKit
import ApplicationServices
import Combine
import Foundation
import LocalAuthentication
import Security

private struct RelayProvision: Decodable {
    let host: String
    let token: String

    static func load() -> Self? {
        let url = URL.applicationSupportDirectory.appendingPathComponent("Switchly/relay.json")
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == getuid(),
              info.st_mode & 0o077 == 0, info.st_size <= 1024,
              let data = try? handle.read(upToCount: 1025) else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }
}

struct RemotePairing: Codable {
    let host: String
    let token: String
    let key: Data

    init(host: String, token: String) throws {
        let raw = host.trimmingCharacters(in: .whitespacesAndNewlines)
        let address = raw.contains("://") ? raw : "https://" + raw
        guard let url = URLComponents(string: address), url.scheme?.lowercased() == "https",
              let name = url.host, !name.isEmpty, name.utf8.allSatisfy({
                  (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 46
              }), url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
              url.path == "" || url.path == "/", url.port.map({ (1...65535).contains($0) }) ?? true,
              token.utf8.count <= 256, !token.contains(where: \.isWhitespace) else {
            throw RemoteFailure.message("请填写中继域名并核对访问令牌")
        }
        self.host = name.lowercased() + (url.port.map { ":\($0)" } ?? "")
        if token.isEmpty, let configured = RelayProvision.load(), configured.host == self.host {
            self.token = configured.token
        } else {
            self.token = token
        }
        self.key = RemoteWire.generate()
    }
}

struct RemoteCredentialStore {
    var read: (String, Bool) throws -> RemotePairing
    var save: (String, RemotePairing) throws -> Void
    var erase: (String) -> Bool

    // File-based login keychains have a separate UI policy from LAContext. Keep it scoped to one synchronous call.
    @MainActor
    func access<T>(interactive: Bool = false, _ operation: () throws -> T) throws -> T {
        if interactive { return try operation() }
        var previous: DarwinBoolean = false
        guard SecKeychainGetUserInteractionAllowed(&previous) == errSecSuccess,
              !previous.boolValue || SecKeychainSetUserInteractionAllowed(false) == errSecSuccess else {
            throw RemoteFailure.message("请在手机控制中授权连接")
        }
        defer {
            if previous.boolValue { SecKeychainSetUserInteractionAllowed(true) }
        }
        return try operation()
    }

    private static func query(_ id: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "local.gpt20x.switchly.mobile.v1",
         kSecAttrAccount as String: id]
    }

    static var keychain: Self {
        Self(read: { id, interactive in
            var request = query(id)
            request[kSecMatchLimit as String] = kSecMatchLimitOne
            request[kSecReturnData as String] = true
            let context = LAContext()
            context.interactionNotAllowed = !interactive
            request[kSecUseAuthenticationContext as String] = context
            var item: CFTypeRef?
            guard SecItemCopyMatching(request as CFDictionary, &item) == errSecSuccess,
                  let data = item as? Data else { throw RemoteFailure.message("需要解锁钥匙串") }
            return try JSONDecoder().decode(RemotePairing.self, from: data)
        }, save: { id, device in
            var request = query(id)
            request[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            request[kSecValueData as String] = try JSONEncoder().encode(device)
            guard SecItemAdd(request as CFDictionary, nil) == errSecSuccess else {
                throw RemoteFailure.message("无法保存配对，请解锁钥匙串")
            }
        }, erase: { id in
            let result = SecItemDelete(query(id) as CFDictionary)
            return result == errSecSuccess || result == errSecItemNotFound
        })
    }
}

@MainActor
final class RemoteControl {
    private unowned let model: AppModel
    private let defaults: UserDefaults
    private let store: RemoteCredentialStore
    private let open: (RemoteConnection, URL, RemotePairing) -> Void
    private let devicesKey = "remotePairedDevices"
    private let legacyID = "paired-device"
    private var links = [String: RemoteConnection]()
    private var answering = Set<String>()
    private let uploads = RemoteUploads()
    private var relayToken: String?
    private lazy var codex: RemoteCodex = {
        let bridge = RemoteCodex { [weak self] event in self?.broadcast(event) }
        bridge.onGeneration = { [weak self] signal in self?.model.makeUsageDashboard().trackGeneration(signal) }
        return bridge
    }()
    private var pending: String?
    private var expiry: Task<Void, Never>?
    private var idleUsage: Task<Void, Never>?
    private var idleCodex: Task<Void, Never>?
    private var listeners = Set<AnyCancellable>()
    var onChange: () -> Void = {}
    var hasStandaloneWork: Bool { codex.hasStandaloneWork }

    func prepareSwitch() {
        if !hasStandaloneWork { codex.stop() }
        releaseUsage()
    }

    private(set) var state = RemoteSettingsState() { didSet { onChange() } }

    init(model: AppModel, defaults: UserDefaults, store: RemoteCredentialStore = .keychain,
         open: @escaping @MainActor (RemoteConnection, URL, RemotePairing) -> Void = { link, url, device in
             link.connect(url, secret: device.key, token: device.token)
         }) {
        self.model = model
        self.defaults = defaults
        self.store = store
        self.open = open
        state.host = defaults.string(forKey: "remoteRelayHost") ?? RelayProvision.load()?.host ?? ""
        state.desktopAnswersEnabled = defaults.bool(forKey: "remoteDesktopAnswers")
        codex.desktopAnswersEnabled = state.desktopAnswersEnabled
        state.desktopTasksEnabled = defaults.bool(forKey: "remoteDesktopTasks")
        codex.desktopTasksEnabled = state.desktopTasksEnabled
        codex.pressResume = { application, thread, verify in
            guard let process = try? DesktopProcess.current(pid: application.processIdentifier) else { return false }
            return DesktopResumeControl.press(in: process, threadID: thread, stillSelected: verify)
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
        for device in state.devices { links[device.id]?.send(message) }
    }

    private func persist() {
        let records = state.devices.map {
            RemoteDeviceState(id: $0.id, name: $0.name, renamed: $0.renamed, lastSeen: $0.lastSeen)
        }
        defaults.set(try? JSONEncoder().encode(records), forKey: devicesKey)
        defaults.set(records.contains { $0.id == legacyID }, forKey: "remoteDevicePaired")
    }

    func restore() {
        guard links.isEmpty else { return }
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
        for device in state.devices { unlock(device.id, interactive: false) }
    }

    func unlock(_ id: String, interactive: Bool = true) {
        guard links[id] == nil, let index = index(id) else { return }
        do {
            let paired = try store.access(interactive: interactive) { try store.read(id, interactive) }
            state.host = paired.host
            relayToken = paired.token
            state.devices[index].locked = false
            state.devices[index].status = "正在连接中继…"
            try start(id, paired)
        } catch {
            state.devices[index].locked = true
            state.devices[index].status = "等待钥匙串授权"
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
            if self.pending == id { self.state.status = status == "离线" ? "等待扫码" : status }
            else if let i = self.index(id) { self.state.devices[i].status = status }
        }
        link.onAuthenticated = { [weak self, weak link] in
            guard let self, let link, self.links[id] === link else { throw RemoteFailure.invalid }
            try self.authenticated(id, device)
        }
        link.onDisconnect = { [weak self, weak link] in
            guard let self, let link, self.links[id] === link, let i = self.index(id) else { return }
            self.state.devices[i].online = false
            self.state.devices[i].lastSeen = Date()
            self.persist()
            self.releaseIfIdle(reconnecting: true)
        }
        link.onRequest = { [weak self, weak link] request in
            guard let self, let link, self.links[id] === link, let i = self.index(id),
                  self.state.devices[i].online else { throw RemoteFailure.invalid }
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

    func pair(host: String, token: String) {
        guard pending == nil else { return }
        do {
            let address = state.paired ? state.host : host
            let new = try RemotePairing(host: address, token: token.isEmpty ? relayToken ?? "" : token)
            let id = UUID().uuidString
            pending = id
            state.host = new.host
            defaults.set(new.host, forKey: "remoteRelayHost")
            let fragment = new.key.map { String(format: "%02x", $0) }.joined()
            state.pairingURL = "https://\(new.host)/#pair=" + fragment
            try start(id, new)
            expiry = Task { [weak self] in
                try? await Task.sleep(for: .seconds(300))
                if !Task.isCancelled, let self, self.pending == id {
                    self.revoke(nil)
                    self.state.status = "配对码已过期"
                }
            }
        } catch {
            revoke(nil)
            state.status = error.localizedDescription
        }
    }

    private func authenticated(_ id: String, _ device: RemotePairing) throws {
        if pending == id {
            do { try store.access { try store.save(id, device) } }
            catch {
                revoke(nil)
                state.status = error.localizedDescription
                throw error
            }
            relayToken = device.token
            expiry?.cancel()
            pending = nil
            state.pairingURL = nil
            state.status = ""
            state.devices.append(RemoteDeviceState(id: id, name: "设备 \(id.prefix(4))"))
        }
        guard let i = index(id) else { throw RemoteFailure.invalid }
        idleCodex?.cancel()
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
            self.pending = nil
            links.removeValue(forKey: pending)?.stop()
            state.pairingURL = nil
            state.status = ""
            return
        }
        guard let i = index(id) else { return }
        links.removeValue(forKey: id)?.revoke(replyTo: replyTo)
        Task { [uploads] in await uploads.release(id) }
        state.devices.remove(at: i)
        if !state.paired { relayToken = nil }
        persist()
        releaseIfIdle(reconnecting: false)
        let removed = try? store.access(interactive: replyTo == nil) { store.erase(id) }
        if removed != true { state.status = "已断开，钥匙串条目未删除" }
    }

    private func releaseIfIdle(reconnecting: Bool) {
        guard !state.devices.contains(where: \.online) else { return }
        releaseUsage()
        idleCodex?.cancel()
        if !reconnecting {
            if !codex.hasStandaloneWork { codex.stop() }
            return
        }
        idleCodex = Task { [weak self] in
            try? await Task.sleep(for: .seconds(45))
            if !Task.isCancelled, let self, !self.codex.hasStandaloneWork { self.codex.stop() }
        }
    }

    func shutdown() {
        revoke(nil)
        links.values.forEach { $0.stop() }
        links.removeAll()
        relayToken = nil
        idleCodex?.cancel()
        codex.stop()
        releaseUsage()
    }

    private func releaseUsage() {
        guard idleUsage != nil else { return }
        idleUsage?.cancel()
        idleUsage = nil
        model.makeUsageDashboard().stop(mobile: true)
    }

    private func usage() -> [String: Any] {
        let dashboard = model.makeUsageDashboard()
        if idleUsage == nil {
            dashboard.open(targets: model.usageTargets, isSwitching: model.isSwitching, mobile: true)
        } else {
            dashboard.configure(model.usageTargets, isSwitching: model.isSwitching)
        }
        idleUsage?.cancel()
        idleUsage = Task { [weak self] in
            try? await Task.sleep(for: .seconds(90))
            if !Task.isCancelled { self?.releaseUsage() }
        }
        var result: [String: Any] = ["loading": dashboard.loading,
            "series": model.slots.map { slot -> [String: Any] in
                ["id": slot.id, "daily": dashboard.reports[slot.id]?.daily ?? [:]]
            }]
        if let reading = dashboard.local, reading.isAvailable, Calendar.current.isDateInToday(reading.dayStart) {
            result["localToday"] = reading.tokens
        }
        return result
    }

    private func accounts() -> [String: Any] {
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
                "plan": slot.planLabel, "current": model.currentSlot == slot.id, "authorized": slot.hasAuthorization,
                "recommended": model.recommendation?.accountID == slot.id, "quotas": quotas
            ]
            account["expiresAt"] = slot.subscriptionExpiresAt?.timeIntervalSince1970
            return account
        }
        var result: [String: Any] = [
            "accounts": rows, "busy": model.busy, "progress": model.switchProgress,
            "autoSwitch": defaults.bool(forKey: "switchOnQuotaStop"),
            "resumeEnabled": defaults.bool(forKey: "resumeAfterSwitch"),
            "host": Host.current().localizedName ?? "Mac"
        ]
        result["notice"] = model.notice
        return result
    }

    private func handle(_ request: [String: Any], device: String) async throws -> [String: Any] {
        guard let method = request["method"] as? String, let args = request["params"] as? [String: Any] else {
            throw RemoteFailure.invalid
        }
        switch method {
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
        case "accessibility": return ["trusted": AXIsProcessTrusted()]
        case "accounts": return accounts()
        case "settings":
            guard let automatic = args["autoSwitch"] as? Bool else { throw RemoteFailure.invalid }
            defaults.set(automatic, forKey: "switchOnQuotaStop")
            model.updateQuotaWatcher()
            onChange()
            return accounts()
        case "refresh":
            if !model.busy && !model.refreshing { model.refresh() }
            return accounts()
        case "switch":
            guard !model.busy, let id = args["account"] as? Int, let mode = args["mode"] as? String,
                  ["wait", "now", "resume"].contains(mode),
                  model.currentSlot != id, model.slots.contains(where: { $0.id == id && $0.hasAuthorization }) else {
                throw RemoteFailure.message("账号不可切换，请刷新账号状态")
            }
            if mode == "resume" && !defaults.bool(forKey: "resumeAfterSwitch") {
                throw RemoteFailure.message("请先在 Mac 开启切换后继续任务")
            }
            model.switchAccount(id, waitForTask: mode == "wait", allowResume: mode == "resume")
            guard model.isSwitching else { throw RemoteFailure.message(model.notice ?? "未开始切换，请检查 Mac") }
            return accounts()
        case "usage": return usage()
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
        case "threads", "thread", "options", "servers", "goal", "send", "enqueue", "queued", "stop", "answer", "resource", "continueTask":
            guard !model.isSwitching || (model.waitingForTask && hasStandaloneWork && !["send","enqueue","queued","continueTask"].contains(method)) else {
                throw RemoteFailure.message("正在切换账号")
            }
            if ["send","enqueue"].contains(method), let tokens = args["uploads"] as? [String] {
                var prepared = args
                prepared["preparedFiles"] = try await uploads.resolve(tokens, device: device)
                guard index(device) != nil, !model.isSwitching else { throw RemoteFailure.invalid }
                return try await codex.handle(["method":method, "params":prepared])
            }
            if method == "answer", let prompt = args["requestId"] as? String {
                guard answering.insert(prompt).inserted else {
                    throw RemoteFailure.message("其他设备正在提交回答")
                }
                defer { answering.remove(prompt) }
                return try await codex.handle(request)
            }
            return try await codex.handle(request)
        default: throw RemoteFailure.message("不支持此操作")
        }
    }
}
