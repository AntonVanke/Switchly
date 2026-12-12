import Combine
import Foundation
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

private struct RemotePairing: Codable {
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

    static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "local.gpt20x.switchly.mobile.v1",
         kSecAttrAccount as String: "paired-device"]
    }

    static func read() throws -> Self {
        var request = query
        request[kSecReturnData as String] = true
        var item: CFTypeRef?
        guard SecItemCopyMatching(request as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { throw RemoteFailure.message("请解锁钥匙串并重新配对") }
        return try JSONDecoder().decode(Self.self, from: data)
    }

    func save() throws {
        let bytes = try JSONEncoder().encode(self)
        var request = Self.query
        request[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        request[kSecValueData as String] = bytes
        var result = SecItemAdd(request as CFDictionary, nil)
        if result == errSecDuplicateItem {
            result = SecItemUpdate(Self.query as CFDictionary, [kSecValueData: bytes] as CFDictionary)
        }
        guard result == errSecSuccess else { throw RemoteFailure.message("无法保存配对，请解锁钥匙串") }
    }
}

@MainActor
final class RemoteControl {
    private unowned let model: AppModel
    private let defaults: UserDefaults
    private let connection = RemoteConnection()
    private let pairedKey = "remoteDevicePaired"
    private lazy var codex = RemoteCodex { [weak self] event in self?.connection.send(event) }
    private var pending: RemotePairing?
    private var expiry: Task<Void, Never>?
    private var idleUsage: Task<Void, Never>?
    private var listeners = Set<AnyCancellable>()
    var onChange: () -> Void = {}
    var hasStandaloneWork: Bool { state.paired && codex.hasStandaloneWork }
    func prepareSwitch() {
        if !hasStandaloneWork { codex.stop() }
        releaseUsage()
    }
    private(set) var state = RemoteSettingsState() { didSet { onChange() } }

    init(model: AppModel, defaults: UserDefaults) {
        self.model = model
        self.defaults = defaults
        state.host = defaults.string(forKey: "remoteRelayHost") ?? RelayProvision.load()?.host ?? ""
        connection.status = { [weak self] in self?.state.status = $0 }
        connection.onAuthenticated = { [weak self] in try self?.authenticated() }
        connection.onDisconnect = { [weak self] in self?.releaseUsage() }
        connection.onRequest = { [weak self] request in
            guard let self, self.state.paired else { throw RemoteFailure.invalid }
            return try await self.handle(request)
        }
        model.$isSwitching.removeDuplicates().sink { [weak self] switching in
            guard let self, switching, self.state.paired else { return }
            self.prepareSwitch()
        }.store(in: &listeners)
        model.objectWillChange.debounce(for: .milliseconds(140), scheduler: RunLoop.main).sink { [weak self] _ in
            self?.connection.send(["event": "accounts"])
        }.store(in: &listeners)
    }

    func restore() {
        guard defaults.bool(forKey: pairedKey) else { return }
        do {
            let paired = try RemotePairing.read()
            state.paired = true
            state.host = paired.host
            try start(paired)
        } catch {
            state.status = "无法读取配对，请重新配对"
        }
    }

    private func start(_ device: RemotePairing) throws {
        guard let url = URL(string: "wss://\(device.host)/ws") else { throw RemoteFailure.invalid }
        connection.connect(url, secret: device.key, token: device.token)
    }

    func pair(host: String, token: String) {
        guard !state.paired, pending == nil else { return }
        do {
            let new = try RemotePairing(host: host, token: token)
            pending = new
            state.host = new.host
            defaults.set(new.host, forKey: "remoteRelayHost")
            let fragment = new.key.map { String(format: "%02x", $0) }.joined()
            state.pairingURL = "https://\(new.host)/#pair=" + fragment
            try start(new)
            expiry = Task { [weak self] in
                try? await Task.sleep(for: .seconds(300))
                if !Task.isCancelled, let self, self.pending != nil {
                    self.revoke()
                    self.state.status = "配对码已过期"
                }
            }
        } catch { state.status = error.localizedDescription }
    }

    private func authenticated() throws {
        if let pending {
            do { try pending.save() }
            catch {
                revoke()
                state.status = error.localizedDescription
                throw error
            }
            expiry?.cancel()
            self.pending = nil
            defaults.set(true, forKey: pairedKey)
            state.pairingURL = nil
            state.paired = true
        }
        guard state.paired else { throw RemoteFailure.invalid }
    }

    func revoke() {
        let paired = state.paired
        defaults.set(false, forKey: pairedKey)
        shutdown()
        state = RemoteSettingsState(host: state.host)
        if paired {
            let status = SecItemDelete(RemotePairing.query as CFDictionary)
            if status != errSecSuccess && status != errSecItemNotFound { state.status = "已断开，钥匙串条目未删除" }
        }
    }

    func shutdown() {
        expiry?.cancel()
        pending = nil
        connection.stop()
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
                "id": slot.id, "name": slot.displayName(hideAddress: defaults.bool(forKey: "hideAccountAddresses")),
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

    private func handle(_ request: [String: Any]) async throws -> [String: Any] {
        guard let method = request["method"] as? String, let args = request["params"] as? [String: Any] else {
            throw RemoteFailure.invalid
        }
        switch method {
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
        case "threads", "thread", "options", "send", "stop", "answer":
            guard !model.isSwitching || (model.waitingForTask && hasStandaloneWork && method != "send") else {
                throw RemoteFailure.message("正在切换账号")
            }
            return try await codex.handle(request)
        default: throw RemoteFailure.message("不支持此操作")
        }
    }
}
