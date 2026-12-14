import AppKit
import SwiftUI

@MainActor
final class AppModel: ObservableObject {
    @Published private(set) var slots: [PanelSlot] = []
    @Published private(set) var selectedSlot: Int?
    @Published private(set) var currentSlot: Int?
    @Published private(set) var recommendation: AccountRecommendation?
    @Published private(set) var quotaStoppedConversation = false
    @Published private(set) var busy = false
    @Published private(set) var pendingWebReleases = 0
    @Published private(set) var refreshing = false
    @Published private(set) var isSwitching = false
    @Published private(set) var waitingForTask = false
    @Published private(set) var switchProgress = ""
    @Published private(set) var removalNotice: String?
    @Published private var actionNotice: String?
    @Published private var loginCheckNotice: String?
    private(set) var notice: String? {
        get { actionNotice ?? loginCheckNotice }
        set { actionNotice = newValue }
    }
    private var retryingLoginCheck = false
    @Published private(set) var loginBrowsers: [LoginBrowser]
    @Published private(set) var canShareLoginLink = false

    private let store: WorkspaceStore
    private let accounts: CodexAccounts
    private let authenticator: AccountAuthenticator
    private let authenticatorQueue = DispatchQueue(label: "local.gpt20x.authenticator", qos: .userInitiated)
    private var removingAuthenticators = Set<UUID>()
    private let verifyExportOwner: @MainActor @Sendable () async throws -> Void
    private var verificationExport: Task<Void, Never>?
    private var exportRequests = Set<UUID>()
    private let desktopSwitch: DesktopAccountSwitch
    private let taskContinuation: DesktopTaskContinuation
    private let preferences: UserDefaults
    private(set) lazy var updater = SwitchlyUpdater(preferences: preferences, mirror: { [weak self] in
        self.flatMap { UpdateMirror(host: $0.remote.state.host) }
    }) { [weak self] in
        guard let self else { return false }
        return !busy && pendingWebReleases == 0 && verificationExport == nil
    }
    private var quotaWatcher: Task<Void, Never>?
    private var lastQuotaAttempt: (turn: String, at: Date)?
    private var lastAutomaticTurn: String?
    private var checkedQuotaEvent: (revision: DesktopTaskContinuation.QuotaEventRevision, process: DesktopProcess)?
    private struct QuotaStop {
        let account: Int
        let process: DesktopProcess
        let task: DesktopTaskContinuation.Pending
        let armedAt: Date
    }
    private let originalHome: URL?
    private let loginLinks: LoginLinkServices
    private let webBrowser: any AccountWebBrowsing
    var checkBilling: ((_ manual: Bool) -> Void)?
    var billingLoginChanged: ((UUID) -> Void)?
    private var billingProgress: [UUID: BillingStatus] = [:]
    var presentWebsite: ((UUID, Int, URL, Bool) throws -> Void)?
    weak var authorizationWindow: (any WorkspaceAuthorizationPresenting)?
    private static let website = URL(string: "https://chatgpt.com/")!
    private let openLoginPage: (@MainActor (URL) -> Bool)?
    private var state: WorkspaceState
    private var storageHealthy = true
    private var observer: OriginalLoginObserver?
    private var operation: Task<Void, Never>?
    private var activeLogin: UUID?
    private struct WebLogin {
        let flow: UUID
        let accountID: Int?
        var profile: UUID?
        var waitingForWebsite: CheckedContinuation<String?, any Error>?
        var sharedExternally = false
    }
    private var webLogin: WebLogin?
    private var pendingLoginURL: URL?
    private var lastLinkAction: UUID?
    private var copiedLinkChangeCount: Int?
    private var refreshTask: Task<Void, Never>?
    private var latestObservation = Date.distantPast
    private var observedLogin: CodexAccountSnapshot?
    private var interruptionCheck: Task<Void, Never>?
    private var timer: Task<Void, Never>?
    @Published private(set) var panelVisible = false
    private var failures: [Int: QuotaRefresh.Failure] = [:]
    private var lastAttempts: [Int: Date] = [:]
    private var captureTask: Task<Void, Never>?
    private var captureAttempt = [Int: Date]()
    private var removingWebsites = Set<UUID>()
    private lazy var usageDashboard = UsageDashboard(accounts: accounts, home: originalHome, directory: store.directory)
    private(set) lazy var remote = RemoteControl(model: self, defaults: preferences)

    init(store: WorkspaceStore = WorkspaceStore(), accounts: CodexAccounts = CodexAccounts(),
         originalHome: URL? = nil, desktopSwitch: DesktopAccountSwitch? = nil,
         taskContinuation: DesktopTaskContinuation? = nil,
         preferences: UserDefaults = .standard, authenticator: AccountAuthenticator = AccountAuthenticator(),
         exportOwner: BackupOwnerAuthentication = BackupOwnerAuthentication(),
         loginLinks: LoginLinkServices = LoginLinkServices(),
         webBrowser: any AccountWebBrowsing = AccountWebBrowser(),
         openLoginPage: (@MainActor (URL) -> Bool)? = nil) {
        self.store = store
        self.accounts = accounts
        self.authenticator = authenticator
        self.verifyExportOwner = exportOwner.verify
        self.originalHome = originalHome
        self.loginLinks = loginLinks
        self.webBrowser = webBrowser
        self.loginBrowsers = loginLinks.browsers()
        self.desktopSwitch = desktopSwitch ?? DesktopAccountSwitch()
        self.taskContinuation = taskContinuation ?? DesktopTaskContinuation(home: originalHome)
        self.preferences = preferences
        self.openLoginPage = openLoginPage
        do { state = try store.load() }
        catch {
            state = WorkspaceState()
            storageHealthy = false
            notice = "本地账号记录读取失败。原文件保存在 " + store.directory.path
        }
        synchronize()
        if storageHealthy { cleanRemovedProfiles() }
    }

    func startMonitoring() {
        guard storageHealthy, observer == nil else { return }
        let monitor = OriginalLoginObserver(accounts: accounts, home: originalHome, onSnapshot: { [weak self] snapshot in
            self?.receivedLogin(snapshot)
        }, onError: { [weak self] error in
            self?.failedLoginCheck(error)
        })
        observer = monitor
        monitor.start()
        updateQuotaWatcher()
        scheduleRefresh()
    }

    func stopMonitoring() {
        cancelVerificationExport()
        quotaWatcher?.cancel()
        quotaWatcher = nil
        interruptionCheck?.cancel()
        observer?.stop()
        observer = nil
        captureTask?.cancel()
        timer?.cancel()
        timer = nil
        cancelOperation()
        refreshTask?.cancel()
    }

    func updateQuotaWatcher() {
        guard preferences.bool(forKey: "switchOnQuotaStop"), observer != nil else {
            quotaWatcher?.cancel()
            quotaWatcher = nil
            checkedQuotaEvent = nil
            return
        }
        guard quotaWatcher == nil else { return }
        let armedAt = Date()
        quotaWatcher = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(10)) } catch { return }
                await self?.checkAutomaticSwitch(armedAt: armedAt)
            }
        }
    }

    func checkAutomaticSwitch(armedAt: Date) async {
        guard preferences.bool(forKey: "switchOnQuotaStop"),
              !busy, !refreshing, let account = currentSlot,
              let login = observedLogin, let process = try? desktopSwitch.desktopState().1,
              let revision = taskContinuation.quotaEventRevision(login: login) else { return }
        if checkedQuotaEvent?.revision == revision && checkedQuotaEvent?.process == process { return }
        guard let task = await taskContinuation.quotaInterruptedTask(login: login, process: process, since: armedAt) else {
            checkedQuotaEvent = (revision, process)
            return
        }
        guard !Task.isCancelled, !busy, !refreshing, account == currentSlot, lastAutomaticTurn != task.turnID else { return }
        if let lastQuotaAttempt, lastQuotaAttempt.turn == task.turnID,
           Date().timeIntervalSince(lastQuotaAttempt.at) < 60 { return }
        lastQuotaAttempt = (task.turnID, Date())
        refresh()
        await refreshTask?.value
        guard !Task.isCancelled, !busy, preferences.bool(forKey: "switchOnQuotaStop"), currentSlot == account,
              let choice = automaticDestination(from: account, at: .now) else { return }
        lastAutomaticTurn = task.turnID
        switchAccount(choice.accountID, waitForTask: false,
                      quotaStop: QuotaStop(account: account, process: process, task: task, armedAt: armedAt))
    }

    func panelOpened() {
        panelVisible = true
        loginBrowsers = loginLinks.browsers()
        observer?.setPanelVisible(true)
        synchronize()
        checkBilling?(false)
        guard storageHealthy, !busy, !refreshing else { return }
        let profiles = accounts.profileIDs()
        if !state.recoverableProfileIDs(from: profiles).isEmpty {
            refresh()
        } else {
            if currentSlot == nil { observer?.checkNow() }
            scheduleRefresh()
        }
    }

    func panelClosed() {
        panelVisible = false
        interruptionCheck?.cancel()
        quotaStoppedConversation = false
        observer?.setPanelVisible(false)
        scheduleRefresh()
    }

    func systemDidWake() {
        synchronize()
        observer?.checkIfChanged()
        checkBilling?(false)
        scheduleRefresh()
    }

    private func nextReads() -> [Int: Date] {
        let profiles = accounts.profileIDs()
        let now = Date()
        let needsAlternative = panelVisible && AccountRecommendation.currentIsExhausted(
            currentSlot.flatMap { state.accounts[$0] }, at: now)
        var next: [Int: Date] = [:]
        for (id, record) in state.accounts {
            let canRead = record.signedIn && state.profileID(for: id).map(profiles.contains) == true
            guard id == currentSlot || canRead else { continue }
            if panelVisible, canRead, record.subscriptionActiveUntil == nil,
               record.plan?.lowercased() != "free", lastAttempts[id] == nil {
                // Older installations may have fresh quota readings but no subscription metadata yet.
                next[id] = .distantPast
                continue
            }
            next[id] = QuotaRefresh.nextRead(for: record, panelVisible: panelVisible,
                focused: id == currentSlot || (panelVisible && id == selectedSlot),
                failure: failures[id], lastAttempt: lastAttempts[id])
            if needsAlternative, canRead, failures[id] == nil, let due = next[id] {
                // Recheck alternatives before their five-minute freshness window closes.
                let retry = max(record.updated.addingTimeInterval(240),
                                lastAttempts[id]?.addingTimeInterval(15) ?? .distantPast)
                next[id] = min(due, retry)
            }
        }
        return next
    }

    private func scheduleRefresh() {
        timer?.cancel()
        timer = nil
        guard observer != nil, storageHealthy, !busy, !refreshing,
              let next = nextReads().values.min() else { return }
        timer = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(max(0.1, next.timeIntervalSinceNow))) }
            catch { return }
            guard let self else { return }
            let now = Date()
            let due = Set(nextReads().compactMap { $0.value <= now ? $0.key : nil })
            if due.isEmpty { scheduleRefresh() } else { refresh(only: due) }
        }
    }

    private func track(_ id: Int, failed: Bool, now: Date = Date()) {
        lastAttempts[id] = now
        failures[id] = failed ? QuotaRefresh.Failure(after: failures[id], now: now) : nil
    }

    private var authorizedIDs: Set<Int> { Set(slots.filter(\.hasAuthorization).map(\.id)) }

    var remoteAccountIssue: String? {
        guard let id = currentSlot, let record = state.accounts[id] else { return nil }
        if slots.first(where: { $0.id == id })?.authorizationExpired == true { return "当前账号授权失效，请重新授权或切换账号" }
        guard AccountRecommendation.currentIsExhausted(record, at: .now) else { return nil }
        return record.spendRestricted == true ? "当前工作区用量受限" : "当前账号额度已用尽，可等待重置或切换账号"
    }

    private func automaticDestination(from id: Int, at now: Date) -> AccountRecommendation? {
        AccountRecommendation.automatic(currentID: id, accounts: state.accounts, authorized: authorizedIDs, at: now)
    }

    private func synchronize() {
        let profiles = accounts.profileIDs()
        slots = state.orderedAccounts.compactMap { id in
            guard var record = state.accounts[id] else { return nil }
            let authorized = state.profileID(for: id).map { profiles.contains($0) } ?? false
            let historical = id != currentSlot && !authorized
            if historical { record.signedIn = true }
            var row = Self.present(id: id, record: record)
            if row.subscriptionPending, row.billingState == .pending,
               let profile = record.browserProfileID, let progress = billingProgress[profile] {
                row.billingState = progress
            }
            row.pinned = state.pinnedAccounts.contains(id)
            row.hasAuthorization = authorized
            if authorized && !record.signedIn { row.state = .expired }
            if row.authorizationExpired {
                row.primary = nil
                row.secondary = nil
                row.subtitle = "请重新授权"
            }
            if historical && row.state == .ready { row.subtitle = "上次可用" }
            return row
        }
        selectedSlot = state.selection.flatMap { state.accounts[$0] != nil ? $0 : nil }
        let now = Date()
        recommendation = currentSlot.flatMap { automaticDestination(from: $0, at: now) }
            ?? AccountRecommendation.choose(currentID: currentSlot, accounts: state.accounts, authorized: authorizedIDs, at: now)
        checkForQuotaInterruption()
    }

    private func checkForQuotaInterruption() {
        interruptionCheck?.cancel()
        guard panelVisible, !busy, let currentSlot, let login = observedLogin,
              let choice = recommendation, case .remaining = choice.reason,
              choice.accountID != currentSlot, state.accounts[currentSlot]?.matches(login) == true else {
            quotaStoppedConversation = false
            return
        }
        interruptionCheck = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            let process = try? desktopSwitch.desktopState().1
            let stopped: Bool
            if let process {
                stopped = await taskContinuation.quotaInterruptedTask(login: login, process: process) != nil
            } else { stopped = false }
            guard !Task.isCancelled else { return }
            quotaStoppedConversation = stopped
        }
    }

    private func persist(_ updated: WorkspaceState) {
        guard storageHealthy else { return }
        do {
            try store.save(updated)
            state = updated
        } catch {
            notice = "账号记录保存失败。" + error.localizedDescription
        }
        synchronize()
    }

    private static func windowLabel(_ minutes: Int?, fallback: String) -> String {
        guard let minutes, minutes > 0 else { return fallback }
        if minutes.isMultiple(of: 1440) { return "\(minutes / 1440) 天" }
        if minutes.isMultiple(of: 60) { return "\(minutes / 60) 小时" }
        return "\(minutes) 分钟"
    }

    static func present(id: Int, record: AccountRecord, now: Date = Date()) -> PanelSlot {
        func convert(_ value: QuotaRecord?, label: String) -> PanelQuota? {
            guard let value else { return nil }
            return PanelQuota(remaining: value.remaining, window: windowLabel(value.minutes, fallback: label),
                              reset: value.resetsAt, minutes: value.minutes)
        }
        let first = convert(record.first, label: "短期")
        let second = convert(record.second, label: "长期")
        let windows = [first, second].compactMap { $0 }
        let depleted = windows.filter { $0.remaining <= 0 }
        let status: PanelSlotState
        let caption: String
        switch AccountRecommendation.availability(of: record, at: now) {
        case .unknown where !record.signedIn && record.error == nil:
            status = .expired; caption = "请重新登录"
        case .unknown:
            status = .unknown
            if record.error != nil { caption = "查询失败 · 待核对" }
            else { caption = windows.isEmpty ? "额度未知" : "上次额度 · 待刷新" }
        case .exhausted:
            status = .exhausted
            let resets = depleted.compactMap(\.reset)
            if record.spendRestricted == true { caption = "工作区用量受限" }
            else if resets.count == depleted.count, let next = resets.max(), next > now {
                caption = next.formatted(date: .abbreviated, time: .shortened) + " 预计恢复"
            } else { caption = "额度用尽" }
        case .usable:
            status = .ready
            let low = windows.first { $0.remaining < 10 }
            caption = low.map { $0.window + "余量低" } ?? "可用"
        }
        var row = PanelSlot(id: id, email: record.email, subtitle: caption, primary: first, secondary: second, state: status)
        row.avatarURL = record.displayAvatarURL
        row.webAvatarBadge = record.displayAvatarBadge
        row.webStatus = record.webStatus
        row.plan = record.plan
        let day = record.subscriptionDate ?? record.currentBillingDay(at: now)
        row.subscriptionExpiryIsManual = record.subscriptionDate != nil
        row.subscriptionIsRenewal = day?.kind == .renewal
        row.subscriptionPending = record.needsBillingDate(at: now) &&
            (record.subscriptionActiveUntil ?? .distantPast) < Calendar.current.startOfDay(for: now)
        if row.subscriptionPending { row.billingState = record.billingStatus }
        row.subscriptionExpiresAt = day?.date ?? (row.subscriptionPending ? nil : record.subscriptionActiveUntil)
        row.updatedAt = record.quotaTimestamp
        if record.signedIn, record.error == nil, record.spendRestricted != true, let credits = record.resetCredits {
            row.resetCredits = credits
            row.resetCreditsReadAt = record.updated
        }
        return row
    }


    func selectSlot(_ id: Int) {
        guard !busy, state.accounts[id] != nil else { return }
        var updated = state
        updated.selection = id
        notice = nil
        persist(updated)
        scheduleRefresh()
    }

    func activate(_ id: Int) {
        selectSlot(id)
    }

    func handleAuthenticator(_ request: WorkspaceAuthenticatorRequest,
                             reply: @escaping @MainActor @Sendable (WorkspaceAuthenticatorResult) -> Void) {
        let id = request.account
        func result(_ bound: Bool?, error: String? = nil) -> WorkspaceAuthenticatorResult {
            WorkspaceAuthenticatorResult(id: request.id, account: id, isBound: bound, error: error)
        }
        guard storageHealthy, let record = state.accounts[id] else {
            reply(result(nil, error: "账号已不可用。"))
            return
        }
        var key = record.authenticatorID
        if request.action == .bind {
            guard let input = request.input, !input.isEmpty, input.utf8.count <= 1024 else {
                reply(result(nil, error: "请输入验证器设置密钥。"))
                return
            }
            if key == nil {
                let newKey = UUID()
                var next = state
                next.accounts[id]?.authenticatorID = newKey
                do { try store.save(next) }
                catch { reply(result(nil, error: "无法保存账号的验证器绑定。")); return }
                state = next
                key = newKey
            }
        }
        guard let key else { reply(result(false)); return }
        authenticatorQueue.async { [vault = authenticator] in
            let account = key.uuidString
            var bound: Bool?
            var current: AuthenticatorCode?
            var message: String?
            do {
                switch request.action {
                case .read:
                    bound = try vault.has(account)
                case .bind:
                    try vault.bind(request.input ?? "", to: account)
                    bound = true
                case .remove:
                    try vault.remove(account)
                    bound = false
                }
                if bound == true { current = try vault.code(for: account) }
            } catch AuthenticatorError.alreadyBound {
                bound = true
                message = AuthenticatorError.alreadyBound.localizedDescription
            } catch {
                message = error.localizedDescription
            }
            let finished = WorkspaceAuthenticatorResult(id: request.id, account: id, isBound: bound,
                                                       code: current?.value, expiresAt: current?.expiresAt, error: message)
            Task { @MainActor in
                guard self.state.accounts[id]?.authenticatorID == key else {
                    reply(WorkspaceAuthenticatorResult(id: request.id, account: id, isBound: nil, error: "账号已移除。"))
                    return
                }
                reply(finished)
            }
        }
    }

    func handleVerificationBackup(_ request: WorkspaceBackupRequest,
                                  showingOwnerCheck: @escaping @MainActor (Bool) -> Void = { _ in },
                                  reply: @escaping @MainActor @Sendable (WorkspaceBackupResult) -> Void) {
        guard storageHealthy else {
            reply(.init(id: request.id, error: "无法读取本机账号记录。"))
            return
        }
        guard !request.password.isEmpty, request.password.utf8.count <= 512,
              (request.file?.count ?? 0) <= AuthenticatorBackup.maximumFileBytes else {
            reply(.init(id: request.id, error: "备份文件或密码格式无效。"))
            return
        }
        if request.action == .backup {
            guard verificationExport == nil, exportRequests.insert(request.id).inserted else {
                reply(.init(id: request.id, error: "请从「备份」重新发起导出。"))
                return
            }
            verificationExport = Task {
                var result = WorkspaceBackupResult(id: request.id)
                defer { if !Task.isCancelled { verificationExport = nil } }
                do {
                    try Task.checkCancellation()
                    try AuthenticatorBackup.validatePassword(request.password)
                    let targets = try verificationBackupTargets()
                    guard !targets.isEmpty else { throw AuthenticatorBackupError.empty }
                    showingOwnerCheck(true)
                    do {
                        defer { showingOwnerCheck(false) }
                        try await verifyExportOwner()
                    }
                    try Task.checkCancellation()
                    let backup = try await accessAuthenticator { vault in
                        try vault.exportBackup(targets: targets, password: request.password)
                    }
                    try Task.checkCancellation()
                    result.file = backup.data
                    result.message = "已备份 " + String(backup.count) + " 个账号。"
                } catch is CancellationError {
                    result.error = BackupOwnerAuthentication.Failure.cancelled.localizedDescription
                } catch { result.error = error.localizedDescription }
                reply(result)
            }
            return
        }
        Task {
            var result = WorkspaceBackupResult(id: request.id)
            do {
                guard let file = request.file else { throw CocoaError(.fileReadCorruptFile) }
                let prepared = try await accessAuthenticator { _ in
                    try AuthenticatorBackup.prepareImport(data: file, password: request.password)
                }
                let targets = try verificationBackupTargets(matching: prepared)
                let summary = try await accessAuthenticator { vault in
                    try vault.importBackup(prepared: prepared, targets: targets)
                }
                var details = ["已导入 " + String(summary.imported) + " 个账号"]
                if summary.alreadyBound > 0 { details.append(String(summary.alreadyBound) + " 个已有绑定") }
                if summary.unmatched > 0 { details.append(String(summary.unmatched) + " 个账号身份无法唯一匹配") }
                if summary.failed > 0 { details.append(String(summary.failed) + " 个失败") }
                result.message = details.joined(separator: "，") + "。" + (summary.failureReason ?? "")
            } catch { result.error = error.localizedDescription }
            reply(result)
        }
    }

    func cancelVerificationExport() {
        verificationExport?.cancel()
        verificationExport = nil
        exportRequests.removeAll()
    }

    private func verificationBackupTargets(matching archive: AuthenticatorBackup.Prepared? = nil) throws -> [TOTPBackupTarget] {
        var next = state
        var assignedKeys = false
        var targets = [TOTPBackupTarget]()
        if let archive {
            let existing = next.accounts.values.map { TOTPBackupIdentity(userID: $0.userID, accountID: $0.accountID, email: $0.email) }
            let reserved = next.recoverableProfileIDs(from: accounts.profileIDs())
            for identity in archive.missingIdentities(comparedTo: existing) {
                next.addAuthenticatorAccount(email: identity.email, userID: identity.userID, workspaceID: identity.accountID,
                                             reserving: reserved)
                assignedKeys = true
            }
        }
        for (id, record) in next.accounts {
            let identity = TOTPBackupIdentity(userID: record.userID, accountID: record.accountID, email: record.email)
            if let key = record.authenticatorID {
                targets.append(.init(identity: identity, account: key.uuidString))
            } else if archive?.matches(identity) == true {
                let key = UUID()
                next.accounts[id]?.authenticatorID = key
                targets.append(.init(identity: identity, account: key.uuidString))
                assignedKeys = true
            }
        }
        if assignedKeys {
            try store.save(next)
            state = next
            synchronize()
        }
        return targets
    }

    private func accessAuthenticator<Value: Sendable>(_ operation: @escaping @Sendable (AccountAuthenticator) throws -> Value) async throws -> Value {
        try await withCheckedThrowingContinuation { done in
            authenticatorQueue.async { [vault = authenticator] in
                done.resume(with: Result { try operation(vault) })
            }
        }
    }

    func removalTarget(_ id: Int) -> AccountRemovalTarget? {
        storageHealthy ? AccountRemovalTarget(id, in: state, currentSlot: currentSlot) : nil
    }

    func removeAccount(_ id: Int) {
        guard storageHealthy, !busy, let record = state.accounts[id] else { return }
        removalNotice = nil
        var next = state
        next.removeAccount(id)
        do { try store.save(next) }
        catch { removalNotice = "删除账号失败。" + error.localizedDescription; return }

        refreshTask?.cancel()
        if currentSlot == id {
            captureTask?.cancel()
            currentSlot = nil
        }
        state = next
        failures.removeValue(forKey: id)
        lastAttempts.removeValue(forKey: id)
        captureAttempt.removeValue(forKey: id)
        notice = nil
        usageDashboard.removeAccount(id)
        synchronize()
        if let profile = record.browserProfileID { authorizationWindow?.retireWebsite(profile: profile) }
        let photos = [record.avatarURL, record.browserAvatarURL, record.browserAppearance?.photo].compactMap { $0 }
        for url in Set(photos) where !state.accounts.values.contains(where: {
            $0.avatarURL == url || $0.browserAvatarURL == url || $0.browserAppearance?.photo == url
        }) {
            AccountAvatars.shared.removeCachedImage(for: url)
        }
        cleanRemovedProfiles()
        scheduleRefresh()
    }

    private func cleanRemovedProfiles() {
        for key in state.pendingAuthenticatorRemovals where removingAuthenticators.insert(key).inserted {
            authenticatorQueue.async { [store = authenticator] in
                do {
                    try store.remove(key.uuidString)
                    Task { @MainActor in
                        self.removingAuthenticators.remove(key)
                        var next = self.state
                        next.pendingAuthenticatorRemovals.remove(key)
                        self.persist(next)
                    }
                } catch {
                    Task { @MainActor in
                        self.removingAuthenticators.remove(key)
                        self.removalNotice = "验证器密钥清理失败，将在下次启动时重试。"
                    }
                }
            }
        }
        var cleaned = false
        for id in state.pendingProfileRemovals where !state.accounts.keys.contains(where: { state.profileID(for: $0) == id }) {
            do {
                try accounts.removeSavedProfile(id, preserving: originalHome)
                state.pendingProfileRemovals.remove(id)
                cleaned = true
            } catch { removalNotice = "本地授权清理失败，将在下次启动时重试。" }
        }
        if cleaned { persist(state) }
        for profile in state.pendingWebsiteRemovals {
            guard !state.accounts.values.contains(where: { $0.browserProfileID == profile }),
                  removingWebsites.insert(profile).inserted else { continue }
            removeWebsite(profile, retries: 2)
        }
    }

    private func removeWebsite(_ profile: UUID, retries: Int) {
        webBrowser.discard(profile: profile) { [weak self] success in
            guard let self else { return }
            if !success, retries > 0 {
                Task {
                    try? await Task.sleep(for: .milliseconds(600))
                    removeWebsite(profile, retries: retries - 1)
                }
                return
            }
            removingWebsites.remove(profile)
            if success {
                state.pendingWebsiteRemovals.remove(profile)
                persist(state)
            } else { removalNotice = "网页数据清理失败，将在下次启动时重试。" }
        }
    }

    func setPinned(_ pinned: Bool, for id: Int) {
        guard !busy, state.accounts[id] != nil else { return }
        var updated = state
        updated.setPinned(pinned, id: id)
        persist(updated)
    }

    func moveAccount(_ id: Int, to target: Int) {
        guard !busy else { return }
        var updated = state
        updated.moveAccount(id, to: target)
        if updated.orderedAccounts != state.orderedAccounts { persist(updated) }
    }

    func setManualExpiry(_ date: Date?, for id: Int, renewal: Bool = false) {
        guard state.accounts[id] != nil else { return }
        var updated = state
        updated.accounts[id]?.subscriptionDate = date.map {
            SubscriptionDateRecord(date: $0, kind: renewal ? .renewal : .expiration)
        }
        persist(updated)
        if date == nil { checkBilling?(true) }
    }

    func receivedLogin(_ reported: CodexAccountSnapshot) {
        guard storageHealthy, reported.fetchedAt >= latestObservation else { return }
        // An expired desktop session says nothing about the separately saved authorization.
        let snapshot = reported.requiresReauthorization ? CodexAccountSnapshot.signedOut(at: reported.fetchedAt) : reported
        retryingLoginCheck = false
        let warning = reported.requiresReauthorization ? "ChatGPT 登录已失效，可切换到已授权账号。" : nil
        if loginCheckNotice != warning { loginCheckNotice = warning }
        latestObservation = snapshot.fetchedAt
        observedLogin = snapshot
        var updated = state
        let result = updated.recordOriginal(snapshot, reservedSlots: updated.recoverableProfileIDs(from: accounts.profileIDs()))
        switch result {
        case .added(let id), .matched(let id):
            currentSlot = id
            track(id, failed: snapshot.quotaError != nil)
            if updated.selection.flatMap({ updated.accounts[$0] }) == nil { updated.selection = id }
        case .signedOut:
            currentSlot = nil
        case .unidentified:
            currentSlot = nil
            if !busy { notice = "本机登录缺少可区分的身份信息。" }
        }
        persist(updated)
        scheduleRefresh()
        if let currentSlot { rememberLoginIfAvailable(currentSlot, snapshot: snapshot) }
    }

    private func failedLoginCheck(_ error: Error, manual: Bool = false) {
        if manual { actionNotice = nil }
        if case CodexAccountError.notChatGPT = error {
            receivedLogin(.signedOut())
            return
        }
        if manual || currentSlot == nil || retryingLoginCheck {
            loginCheckNotice = error.localizedDescription
        }
        retryingLoginCheck = true
    }

    private func rememberLoginIfAvailable(_ id: Int, snapshot: CodexAccountSnapshot) {
        guard !snapshot.requiresReauthorization, observer != nil, captureTask == nil, !busy, state.profileID(for: id) == nil,
              Date().timeIntervalSince(captureAttempt[id] ?? .distantPast) >= 300 else { return }
        captureAttempt[id] = Date()
        captureTask = Task {
            defer { captureTask = nil }
            do {
                let pending = try await accounts.captureOriginalProfile(home: originalHome, expected: snapshot)
                defer { pending.discard() }
                try Task.checkCancellation()
                guard !busy, currentSlot == id, state.profileID(for: id) == nil,
                      state.matchingAccount(for: pending.snapshot) == id else { return }
                _ = try store.register(pending, in: &state, select: false)
                synchronize()
            } catch {
                // The account stays available as an observed identity. Explicit OAuth
                // remains available for storage modes that do not support local copying.
            }
        }
    }

    func switchAccount(_ id: Int, waitForTask: Bool = false, allowResume: Bool = true) {
        switchAccount(id, waitForTask: waitForTask, quotaStop: nil, allowResume: allowResume)
    }

    private func switchAccount(_ id: Int, waitForTask: Bool, quotaStop: QuotaStop?, allowResume: Bool = true) {
        guard storageHealthy, !busy, !updater.state.installing else { return }
        guard waitForTask || !remote.hasStandaloneWork else {
            notice = "手机发起的任务仍在执行，请选择任务结束后切换。"
            return
        }
        guard let expected = state.accounts[id], let profile = state.profileID(for: id),
              accounts.hasProfile(for: profile), expected.signedIn else {
            notice = "请先授权此账号，再切换登录。"
            synchronize()
            return
        }
        let wasMonitoring = observer != nil
        observer?.stop()
        observer = nil
        timer?.cancel()
        let previousRefresh = refreshTask
        previousRefresh?.cancel()
        let previousCapture = captureTask
        previousCapture?.cancel()
        switchProgress = "正在核对账号…"
        isSwitching = true
        busy = true
        notice = nil
        operation = Task {
            defer {
                busy = false
                isSwitching = false
                switchProgress = ""
                operation = nil
                synchronize()
                if wasMonitoring { startMonitoring(); observer?.setPanelVisible(panelVisible) }
                scheduleRefresh()
            }
            await previousRefresh?.value
            await previousCapture?.value
            do {
                if waitForTask && remote.hasStandaloneWork {
                    waitingForTask = true
                    switchProgress = "正在等待手机发起的任务结束…"
                    defer { waitingForTask = false }
                    while remote.hasStandaloneWork {
                        try await Task.sleep(for: .milliseconds(500))
                    }
                    try Task.checkCancellation()
                    remote.prepareSwitch()
                }
                guard let (origin, live) = try await switchLogins(id: id, profile: profile, expected: expected) else { return }
                if let quotaStop {
                    guard state.accounts[quotaStop.account]?.matches(origin) == true,
                          AccountRecommendation.currentIsExhausted(AccountRecord(snapshot: origin), at: .now),
                          AccountRecommendation.automaticRemaining(AccountRecord(snapshot: live), at: .now) != nil else { return }
                }
                updateProfile(profile, owner: id, result: .success(live))
                let initial = waitForTask ? try desktopSwitch.desktopState() : nil
                var tracked: DesktopTaskContinuation.Pending?
                if let (bundle, candidate) = initial, let process = candidate {
                    guard origin.hasActiveLogin else {
                        notice = "当前未登录或登录已失效，无法确认任务状态。可直接切换账号。"
                        return
                    }
                    if let task = await taskContinuation.capture(login: origin, process: process) {
                        tracked = task
                        try await waitForCompletion(task, login: origin, process: process, bundle: bundle)
                        let refreshed = try await accounts.readOriginal(home: originalHome)
                        guard AccountRecord(snapshot: origin).matches(refreshed) else { throw DesktopSwitchError.taskChanged }
                    } else if !(await taskContinuation.canSwitchWhileIdle(login: origin, process: process)) {
                        throw DesktopSwitchError.unknownActivity
                    }
                }
                var verifiedLogin: CodexAccountSnapshot?
                var interrupted = tracked
                var originalThread: String?
                var background = [DesktopTaskContinuation.Pending]()
                var requestedQuitAt: Date?
                let resumeEnabled = origin.hasActiveLogin && allowResume && preferences.bool(forKey: "resumeAfterSwitch")
                let reopened = try await desktopSwitch.perform(onProgress: { self.switchProgress = $0 },
                                                               beforeQuit: { process in
                    if resumeEnabled, let process,
                       let selected = self.taskContinuation.selectedLocalThreadID(login: origin) {
                        originalThread = selected
                        background = await self.taskContinuation.backgroundTasks(login: origin, process: process, excluding: selected)
                        if self.taskContinuation.selectedLocalThreadID(login: origin) != selected {
                            background = []
                            originalThread = nil
                        }
                    }
                    if let quotaStop {
                        guard self.preferences.bool(forKey: "switchOnQuotaStop"), process == quotaStop.process,
                              let stopped = await self.taskContinuation.quotaInterruptedTask(login: origin, process: quotaStop.process, since: quotaStop.armedAt),
                              stopped.threadID == quotaStop.task.threadID, stopped.turnID == quotaStop.task.turnID
                        else { throw DesktopSwitchError.taskChanged }
                        interrupted = stopped
                    } else if let initial {
                        guard process == initial.1 else { throw DesktopSwitchError.processChanged }
                        guard let process else { return }
                        if let tracked {
                            guard await self.taskContinuation.activity(of: tracked, login: origin) == .finished else {
                                throw DesktopSwitchError.taskChanged
                            }
                        } else if !(await self.taskContinuation.canSwitchWhileIdle(login: origin, process: process)) {
                            throw DesktopSwitchError.unknownActivity
                        }
                    } else if let process, origin.hasActiveLogin {
                        interrupted = await self.taskContinuation.capture(login: origin, process: process)
                        if interrupted == nil {
                            interrupted = await self.taskContinuation.quotaInterruptedTask(login: origin, process: process)
                        }
                    }
                    if resumeEnabled { requestedQuitAt = .now }
                }) {
                    let storage = try await LocalAccountSwitch.prepare(accounts: self.accounts, originalHome: self.originalHome,
                        targetProfile: profile, target: expected, expectedOriginal: origin,
                        backupDirectory: self.store.directory.appendingPathComponent("SwitchRecovery", isDirectory: true))
                    return DesktopActivationTransaction(activate: {
                        if let requestedQuitAt {
                            background = background.map { $0.afterQuit(requestedAt: requestedQuitAt) }
                            if !waitForTask, quotaStop == nil {
                                interrupted = interrupted?.afterQuit(requestedAt: requestedQuitAt)
                            }
                        }
                        // ChatGPT has now exited. Preserve its last login, including any
                        // credentials refreshed between panel display and normal quit.
                        if origin.hasActiveLogin { try await self.saveDepartingLogin(origin) }
                        try await storage.activate()
                    }, verify: { phase in
                        // The target was authenticated before quitting. Check its identity locally
                        // before launch, then check it again with live account data after launch.
                        verifiedLogin = try await storage.verify(includeUsage: phase == .afterLaunch)
                    },
                       rollback: { try await storage.rollback() }, finish: { storage.finish() })
                }
                if let verifiedLogin { receivedLogin(verifiedLogin) }
                if interrupted != nil || !background.isEmpty, let verifiedLogin {
                    let available = AccountRecommendation.availability(of: AccountRecord(snapshot: verifiedLogin), at: .now)
                    let automatically: Bool
                    if case .usable(let remaining) = available, (remaining ?? 0) > 0 {
                        automatically = resumeEnabled && preferences.bool(forKey: "resumeAfterSwitch")
                    } else {
                        automatically = false
                    }
                    switchProgress = automatically ? "正在恢复本地对话…" : "正在返回原会话…"
                    notice = await taskContinuation.recover(selected: interrupted, others: background, original: originalThread,
                        login: verifiedLogin, desktop: reopened, automatically: automatically, waited: waitForTask)
                } else {
                    notice = "已切换账号。"
                }
            } catch is CancellationError {
                notice = "已取消等待切换。"
            } catch {
                notice = error.localizedDescription
            }
        }
    }

    private func switchLogins(id: Int, profile: Int, expected: AccountRecord) async throws
        -> (origin: CodexAccountSnapshot, target: CodexAccountSnapshot)? {
        async let targetRead = accounts.read(slot: profile)
        let origin = try await accounts.readOriginal(home: originalHome)
        if !origin.hasActiveLogin { receivedLogin(origin) }
        if origin.hasActiveLogin && expected.matches(origin) {
            receivedLogin(origin)
            notice = "此账号已是当前登录。"
            return nil
        }
        let target: CodexAccountSnapshot
        do { target = try await targetRead }
        catch CodexAccountError.signInRequired { target = .signedOut() }
        guard target.hasActiveLogin else {
            var updated = state
            updated.accounts[id]?.signedIn = false
            updated.accounts[id]?.error = nil
            persist(updated)
            notice = "目标账号的授权已失效，请在 Mac 重新授权此账号。"
            return nil
        }
        guard expected.matches(target) else {
            updateProfile(profile, owner: id, result: .success(target))
            notice = "保存的登录已变化，请重新授权此账号。"
            return nil
        }
        return (origin, target)
    }

    private func waitForCompletion(_ task: DesktopTaskContinuation.Pending, login: CodexAccountSnapshot,
                                   process: DesktopProcess, bundle: URL) async throws {
        waitingForTask = true
        switchProgress = "正在等待当前任务结束…"
        defer { waitingForTask = false }
        while true {
            try Task.checkCancellation()
            guard try desktopSwitch.isRunning(process, at: bundle) else { throw DesktopSwitchError.processChanged }
            switch await taskContinuation.activity(of: task, login: login) {
            case .finished: return
            case .changed: throw DesktopSwitchError.taskChanged
            case .working: try await Task.sleep(for: .seconds(1))
            }
        }
    }

    private func saveDepartingLogin(_ snapshot: CodexAccountSnapshot) async throws {
        // An expired default login may coexist with a valid independent authorization.
        // The transaction still backs up the default file for rollback.
        guard !snapshot.requiresReauthorization, !state.ignoresAutomaticLogin(snapshot) else { return }
        if let id = state.matchingAccount(for: snapshot), let profile = state.profileID(for: id),
           accounts.hasProfile(for: profile) {
            do {
                try await accounts.refreshSavedProfile(profile, fromOriginal: originalHome, expected: snapshot)
                return
            } catch LocalSwitchError.mismatchedLogin {
                // The saved profile no longer identifies this person. Preserve the current
                // verified login in its own new profile and leave the old directory alone.
            } catch CodexAccountError.signInRequired {
                // The saved profile has expired. Capture only the verified desktop login.
            }
        }
        let pending = try await accounts.captureOriginalProfile(home: originalHome, expected: snapshot)
        defer { pending.discard() }
        let result = try store.register(pending, in: &state, select: false)
        switch result {
        case .added, .matched: return
        case .signedOut, .unidentified: throw CodexAccountError.invalidReply
        }
    }

    func addAccount() { addAccount(using: .builtIn) }
    func addAccount(using destination: LoginDestination) { addAccount(matching: nil, using: destination) }

    func authorizeAccount(_ id: Int) { authorizeAccount(id, using: .builtIn) }
    func authorizeAccount(_ id: Int, using destination: LoginDestination) {
        guard state.accounts[id] != nil else { return }
        addAccount(matching: id, using: destination)
    }

    func openAccountWebsite(_ id: Int, login: Bool = false) {
        guard !busy, storageHealthy, let record = state.accounts[id] else { return }
        let profile = record.browserProfileID ?? UUID()
        if record.browserProfileID == nil {
            var updated = state
            guard updated.bindBrowserProfile(profile, to: id) else { return }
            persist(updated)
            guard state.accounts[id]?.browserProfileID == profile else { return }
        }
        showWebsite(profile: profile, account: id, url: login ? Self.website.appendingPathComponent("auth/login") : Self.website)
    }

    private func showWebsite(profile: UUID, account: Int, url: URL = AppModel.website, afterAuthorization: Bool = false) {
        do {
            if let presentWebsite {
                try presentWebsite(profile, account, url, afterAuthorization)
                webBrowser.close(profile: profile)
            } else {
                try openWebWindow(profile: profile, url: url, account: account)
            }
            notice = nil
        } catch { notice = "无法打开内置浏览器。" + error.localizedDescription }
    }

    private func openWebWindow(profile: UUID, url: URL, account: Int?) throws {
        let title = account.flatMap { id in slots.first { $0.id == id } }
            .map { $0.displayName(hideAddress: UserDefaults.standard.bool(forKey: "hideAccountAddresses")) } ?? "添加账号"
        try webBrowser.open(profile: profile, url: url, title: title) { [weak self] email, avatar in
            self?.receivedWebAvatar(avatar, email: email, profile: profile)
        }
    }

    func receivedWebAvatar(_ avatar: URL?, badge: WebAvatarBadge? = nil, email: String?, profile: UUID) {
        var updated = state
        let photo = avatar.flatMap { CodexAccountSnapshot.isUsableAvatarURL($0) ? $0 : nil }
        if updated.recordBrowserAvatar(photo, badge: badge, email: email, profile: profile) {
            let wasMismatch = state.accounts.values.contains { $0.browserProfileID == profile && $0.browserAppearance?.mismatched == true }
            persist(updated)
            if wasMismatch { billingLoginChanged?(profile) }
        }
    }

    func billingProfiles(at now: Date = .now, manual: Bool) -> [UUID] {
        guard storageHealthy, !busy else { return [] }
        let order = state.orderedAccounts
        let priority = currentSlot.map { [$0] } ?? []
        return (priority + order.filter { $0 != currentSlot }).compactMap { id in
            guard let account = state.accounts[id], account.signedIn, account.webStatus == .signedIn,
                  account.browserAppearance?.mismatched != true, account.email?.isEmpty == false,
                  account.personalPlan != nil, account.subscriptionDate == nil else { return nil }
            let known = account.currentBillingDay(at: now)?.date ?? account.subscriptionActiveUntil
            let dueToday = known.map { Calendar.current.isDate($0, inSameDayAs: now) } == true
            guard account.needsBillingDate(at: now) || (manual && dueToday) else { return nil }
            return account.browserProfileID
        }
    }

    func setBillingProgress(_ status: BillingStatus?, profile: UUID) {
        billingProgress[profile] = status
        guard let index = slots.firstIndex(where: { state.accounts[$0.id]?.browserProfileID == profile }),
              slots[index].subscriptionPending, let account = state.accounts[slots[index].id] else { return }
        let next = account.billingStatus == .pending ? status ?? .pending : account.billingStatus
        if slots[index].billingState != next { slots[index].billingState = next }
    }

    func receivedBilling(_ event: WorkspaceReply, profile: UUID) -> BillingStatus? {
        let matches = state.accounts.filter { $0.value.browserProfileID == profile }
        guard matches.count == 1, let (id, account) = matches.first, account.signedIn, account.webStatus == .signedIn,
              account.subscriptionDate == nil, account.browserAppearance?.mismatched != true else { return nil }
        var updated = state
        if let status = event.status, status.requiresLogin {
            if updated.recordWebStatus(status, profile: profile) { persist(updated) }
            return .login
        }
        guard let period = event.billingPeriod, let email = event.email else {
            return event.billingIssue ?? .unconfirmed
        }
        if updated.recordCheckedWebIdentity(email: email, profile: profile) {
            persist(updated)
            return .mismatch
        }
        guard updated.recordBillingPeriod(period, profile: profile, email: email) else { return .unconfirmed }
        persist(updated)
        return state.accounts[id]?.billingPeriod == period ? nil : .unconfirmed
    }

    var missingWebPortraits: [UUID] {
        state.accounts.values.compactMap { record in
            guard record.webStatus == .signedIn, record.browserAppearance?.mismatched != true,
                  record.displayAvatarURL == nil, record.displayAvatarBadge == nil else { return nil }
            return record.browserProfileID
        }
    }

    func receivedWebStatus(_ status: WebSignInStatus, profile: UUID) {
        var updated = state
        if updated.recordWebStatus(status, profile: profile) {
            persist(updated)
            billingLoginChanged?(profile)
        }
    }

    func invalidateWebLogin(profile: UUID, previously: WebSignInStatus) {
        var updated = state
        if updated.invalidateWebLogin(profile: profile, previously: previously) { persist(updated) }
    }

    func receivedCheckedWebIdentity(_ email: String, profile: UUID) {
        var updated = state
        if updated.recordCheckedWebIdentity(email: email, profile: profile) {
            persist(updated)
            billingLoginChanged?(profile)
        }
    }

    func prepareWebStatusesForThisMac() {
        let key = "webLoginHost" as CFString
        let stored = CFPreferencesCopyValue(key, kCFPreferencesCurrentApplication, kCFPreferencesCurrentUser, kCFPreferencesCurrentHost) as? String
        let knownHost = stored.flatMap(UUID.init(uuidString:))
        let host = knownHost ?? UUID()
        if knownHost == nil {
            CFPreferencesSetValue(key, host.uuidString as CFString, kCFPreferencesCurrentApplication, kCFPreferencesCurrentUser, kCFPreferencesCurrentHost)
            CFPreferencesSynchronize(kCFPreferencesCurrentApplication, kCFPreferencesCurrentUser, kCFPreferencesCurrentHost)
        }
        var updated = state
        if updated.prepareWebStatuses(for: host) { persist(updated) }
    }

    var workspaceAccounts: [WorkspaceAccountItem] {
        workspaceAccounts(hideAddresses: UserDefaults.standard.bool(forKey: "hideAccountAddresses"))
    }

    func workspaceAccounts(hideAddresses hidden: Bool) -> [WorkspaceAccountItem] {
        let names = slots.map { $0.displayName(hideAddress: hidden) }
        let counts = Dictionary(grouping: names, by: { $0 }).mapValues(\.count)
        return slots.compactMap { slot in
            guard let record = state.accounts[slot.id] else { return nil }
            let name = slot.displayName(hideAddress: hidden)
            return WorkspaceAccountItem(id: slot.id, profile: record.browserProfileID,
                                        title: counts[name] == 1 ? name : name + " · 账号 " + slot.number, status: record.webStatus,
                                        wasSignedIn: record.browserWasSignedIn == true, current: slot.id == currentSlot,
                                        email: record.email?.trimmingCharacters(in: .whitespacesAndNewlines),
                                        badge: hidden ? nil : slot.webAvatarBadge, planLabel: slot.planLabel,
                                        webIdentityMismatch: record.browserAppearance?.mismatched == true,
                                        subscriptionDay: slot.subscriptionDay, subscriptionIsRenewal: slot.subscriptionIsRenewal,
                                        authorizationExpired: slot.authorizationExpired)
        }
    }

    func workspaceFailed() { notice = "账号窗口未能打开，请重试。" }

    func webEnrollmentReady(flow: UUID, profile: UUID, email: String?) {
        guard let login = webLogin, login.flow == flow, login.profile == profile,
              let waiter = login.waitingForWebsite else { return }
        webLogin?.waitingForWebsite = nil
        waiter.resume(returning: email?.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private func finishWebLogin(succeeded: Bool = false, account: Int? = nil) {
        guard let login = webLogin else { return }
        webLogin = nil
        login.waitingForWebsite?.resume(throwing: CancellationError())
        guard let profile = login.profile else { return }
        pendingWebReleases += 1
        let release = { [weak self] in
            guard let self else { return }
            if !state.accounts.values.contains(where: { $0.browserProfileID == profile }) {
                webBrowser.discard(profile: profile)
            }
            pendingWebReleases -= 1
        }
        if let authorizationWindow {
            authorizationWindow.endAuthorization(flow: login.flow, profile: profile, succeeded: succeeded, account: account, onRelease: release)
        } else { release() }
    }

    func cancelWorkspaceAuthorization(flow: UUID) {
        if activeLogin == flow { cancelOperation() }
    }

    func useLoginLink(_ destination: LoginDestination) {
        guard canShareLoginLink, let url = pendingLoginURL else { return }
        let action = UUID()
        lastLinkAction = action
        let target: LoginBrowser
        switch destination {
        case .builtIn:
            guard let context = webLogin else { return }
            guard let authorizationWindow else { workspaceFailed(); return }
            let profile = context.profile ?? context.accountID.flatMap { state.accounts[$0]?.browserProfileID } ?? UUID()
            webLogin?.profile = profile
            do {
                let title = workspaceAccounts.first(where: { $0.id == context.accountID })?.title ?? "添加账号"
                try authorizationWindow.showAuthorization(flow: context.flow, profile: profile,
                                                         account: context.accountID, title: title, url: url)
                notice = nil
            } catch { notice = "无法打开内置浏览器，可选择其他浏览器继续。" }
            return
        case .copyLink:
            if let changeCount = loginLinks.copy(url) {
                webLogin?.sharedExternally = true
                copiedLinkChangeCount = changeCount
                notice = "登录链接已复制。"
            } else {
                notice = "复制失败，请重试或选择浏览器。"
            }
            return
        case .systemDefault:
            if let openLoginPage {
                let opened = openLoginPage(url)
                if opened { webLogin?.sharedExternally = true }
                notice = opened ? nil : "浏览器未能打开，请选择其他浏览器或复制链接。"
                return
            }
            guard let browser = LoginBrowser.systemDefault(in: loginLinks.browsers()) else {
                notice = "找不到默认浏览器，请选择浏览器或复制链接。"
                return
            }
            target = browser
        case .browser(let browser):
            target = browser
        }
        notice = nil
        Task { [weak self] in
            guard let self, lastLinkAction == action else { return }
            webLogin?.sharedExternally = true
            let opened = await loginLinks.openInBrowser(url, target)
            guard lastLinkAction == action, !opened else { return }
            notice = "无法打开" + target.name + "，请重新选择或复制链接。"
        }
    }

    private func endLoginLink() {
        activeLogin = nil
        lastLinkAction = nil
        pendingLoginURL = nil
        canShareLoginLink = false
        if let copiedLinkChangeCount { loginLinks.clearCopy(copiedLinkChangeCount) }
        copiedLinkChangeCount = nil
    }

    private func addAccount(matching accountID: Int?, using destination: LoginDestination) {
        guard storageHealthy, operation == nil, !updater.state.installing else { return }
        let expected = accountID.flatMap { state.accounts[$0] }
        let previousRefresh = refreshTask
        previousRefresh?.cancel()
        let login = UUID()
        activeLogin = login
        webLogin = WebLogin(flow: login, accountID: accountID)
        busy = true
        notice = nil
        operation = Task { [self] in
            var authorizedInWorkspace = false
            var enrolledAccount: Int?
            defer {
                endLoginLink()
                synchronize()
                finishWebLogin(succeeded: authorizedInWorkspace, account: enrolledAccount)
                busy = false
                operation = nil
                scheduleRefresh()
            }
            do {
                await previousRefresh?.value
                try Task.checkCancellation()
                let webFirst = accountID == nil && destination == .builtIn
                var webEmail: String?
                if webFirst {
                    guard let authorizationWindow else { workspaceFailed(); return }
                    let profile = UUID()
                    webLogin?.profile = profile
                    webEmail = try await withCheckedThrowingContinuation { waiter in
                        webLogin?.waitingForWebsite = waiter
                        do { try authorizationWindow.showWebEnrollment(flow: login, profile: profile) }
                        catch {
                            webLogin?.waitingForWebsite = nil
                            waiter.resume(throwing: error)
                        }
                    }
                    try Task.checkCancellation()
                }
                let pending = try await accounts.authorizeProfile(linkDidExpire: { [weak self] in
                    Task { @MainActor in
                        guard let self, self.activeLogin == login else { return }
                        self.endLoginLink()
                        self.notice = nil
                    }
                }) { [weak self] url in
                    Task { @MainActor in
                        guard let self, self.activeLogin == login else { return }
                        self.pendingLoginURL = url
                        self.canShareLoginLink = true
                        self.useLoginLink(destination)
                    }
                }
                defer { pending.discard() }
                try Task.checkCancellation()
                if let expected, !expected.matches(pending.snapshot) {
                    notice = "官方登录页返回了另一个账号。请重新选择要授权的账号。"
                    return
                }
                if webLogin?.sharedExternally == false, let webEmail, !webEmail.isEmpty,
                   let authorizedEmail = pending.snapshot.email,
                   webEmail.caseInsensitiveCompare(authorizedEmail.trimmingCharacters(in: .whitespacesAndNewlines)) != .orderedSame {
                    notice = "网页版与授权页使用了不同账号，请选择同一账号。"
                    return
                }
                var reusable: Int?
                if accountID == nil, let known = state.matchingAccount(for: pending.snapshot),
                   let profile = state.profileID(for: known), accounts.hasProfile(for: profile),
                   let previous = try? await accounts.read(slot: profile),
                   state.accounts[known]?.matches(previous) == true, previous.quotaError == nil {
                    reusable = profile
                }
                try Task.checkCancellation()
                // The login observer may have added the same person while OAuth was in progress.
                let webProfile = webLogin?.sharedExternally == false ? webLogin?.profile : nil
                let result = try store.register(pending, in: &state, reusingProfile: reusable, browserProfile: webProfile,
                                                websiteSignedIn: webFirst && webProfile != nil)
                switch result {
                case .added(let id), .matched(let id):
                    notice = nil
                    observer?.checkNow()
                    authorizedInWorkspace = webProfile != nil && state.accounts[id]?.browserProfileID == webProfile
                    if webFirst, webProfile != nil { enrolledAccount = id }
                case .signedOut, .unidentified:
                    notice = "未能确认这次授权的账号身份。"
                }
            } catch {
                if !Task.isCancelled { notice = error.localizedDescription }
            }
        }
    }

    func cancelOperation() {
        guard let operation else { return }
        if waitingForTask { operation.cancel(); return }
        guard !isSwitching else { return }
        endLoginLink()
        finishWebLogin()
        operation.cancel()
        notice = "已取消添加账号。"
    }

    func refresh() {
        refresh(only: nil)
    }

    private func refresh(only due: Set<Int>?) {
        guard storageHealthy, !busy, !refreshing else { return }
        timer?.cancel()
        synchronize()
        refreshing = true
        refreshTask = Task {
            defer {
                refreshing = false
                refreshTask = nil
                synchronize()
                scheduleRefresh()
                if !Task.isCancelled { checkBilling?(due == nil) }
            }
            if due == nil || currentSlot.map({ due?.contains($0) == true }) == true {
                do {
                    let snapshot = try await accounts.readOriginal(home: originalHome)
                    try Task.checkCancellation()
                    receivedLogin(snapshot)
                } catch {
                    guard !Task.isCancelled else { return }
                    if let id = currentSlot { track(id, failed: true) }
                    failedLoginCheck(error, manual: due == nil)
                    observer?.checkNow()
                }
            }
            let discovered = accounts.profileIDs()
            var owner: [Int: Int] = [:]
            for id in state.accounts.keys {
                if let profile = state.profileID(for: id) { owner[profile] = id }
            }
            let known = owner.compactMap { profile, account in
                discovered.contains(profile) && account != currentSlot && (due?.contains(account) ?? true) ? profile : nil
            }
            let unknown = due == nil ? state.recoverableProfileIDs(from: discovered) : []
            let ids = Set(known).union(unknown).sorted()
            let service = accounts
            // Bound the number of official app-server processes for larger account lists.
            for start in stride(from: 0, to: ids.count, by: 3) {
                guard !Task.isCancelled else { return }
                let batch = ids[start..<min(start + 3, ids.count)]
                await withTaskGroup(of: (Int, Result<CodexAccountSnapshot, Error>).self) { group in
                    for profile in batch {
                        group.addTask {
                            do { return (profile, .success(try await service.read(slot: profile))) }
                            catch { return (profile, .failure(error)) }
                        }
                    }
                    for await (profile, result) in group {
                        guard !Task.isCancelled else { continue }
                        updateProfile(profile, owner: owner[profile], result: result)
                    }
                }
            }
        }
    }

    private func updateProfile(_ profile: Int, owner: Int?, result: Result<CodexAccountSnapshot, Error>) {
        var updated = state
        if let owner {
            guard owner != currentSlot, updated.profileID(for: owner) == profile,
                  let previous = updated.accounts[owner] else { return }
            switch result {
            case .success(let snapshot):
                guard snapshot.fetchedAt >= previous.updated else { return }
                track(owner, failed: snapshot.quotaError != nil)
                if previous.matches(snapshot) {
                    _ = updated.registerProfile(snapshot, profileID: profile)
                    if snapshot.requiresReauthorization {
                        updated.accounts[owner]?.signedIn = false
                        updated.accounts[owner]?.error = nil
                    }
                } else {
                    updated.accounts[owner]?.signedIn = false
                    updated.accounts[owner]?.error = nil
                }
            case .failure(let error):
                track(owner, failed: true)
                if case CodexAccountError.signInRequired = error {
                    updated.accounts[owner]?.signedIn = false
                    updated.accounts[owner]?.error = nil
                } else {
                    updated.accounts[owner]?.error = error.localizedDescription
                }
            }
        } else if case .success(let snapshot) = result, snapshot.signedIn {
            if let existing = updated.matchingAccount(for: snapshot), updated.profileID(for: existing) != nil { return }
            _ = updated.registerProfile(snapshot, profileID: profile)
        } else { return }
        persist(updated)
    }
}

extension AppModel {
    var usageTargets: [UsageTarget] {
        let existing = accounts.profileIDs()
        let activeHome = originalHome ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex", isDirectory: true)
        return state.accounts.keys.sorted().compactMap { id in
            guard let record = state.accounts[id] else { return nil }
            var savedHome: URL?
            if let profile = state.profileID(for: id), record.signedIn, existing.contains(profile) {
                savedHome = try? accounts.home(for: profile)
            }
            let active = currentSlot == id
            return UsageTarget(id: id, identity: UsageIdentity(record), home: active ? activeHome : savedHome,
                               fallback: active ? savedHome : nil)
        }
    }

    func makeUsageDashboard() -> UsageDashboard {
        usageDashboard
    }
}
