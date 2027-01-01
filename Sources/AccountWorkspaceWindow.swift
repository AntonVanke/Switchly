import AppKit
import ApplicationServices
import Combine

@MainActor
protocol WorkspaceAuthorizationPresenting: AnyObject {
    func retireWebsite(profile: UUID)
    func showWebEnrollment(flow: UUID, profile: UUID) throws
    func showAuthorization(flow: UUID, profile: UUID, account: Int?, title: String, url: URL) throws
    func endAuthorization(flow: UUID, profile: UUID, succeeded: Bool, account: Int?, onRelease: @escaping () -> Void)
}

extension WorkspaceAuthorizationPresenting {
    func retireWebsite(profile: UUID) {}
}

@MainActor
final class AccountWorkspaceWindow: WorkspaceAuthorizationPresenting {
    private struct Authorization {
        let profile: UUID
        let process: Process
        var onRelease: (() -> Void)?
    }
    private var authorizations: [UUID: Authorization] = [:]
    private let model: AppModel
    private lazy var dashboard = model.makeUsageDashboard()
    private let executable: URL
    private let defaults: UserDefaults
    private(set) lazy var loginItem = LoginItemController(defaults: defaults)
    private struct SettingsState: Equatable {
        let preferences: WorkspaceSettingsPreferences
        let busy: Bool
        let removalNotice: String?
        let update: UpdateState
        let remote: RemoteSettingsState
        let loginItem: LoginItemState
    }
    private var lastSettings: SettingsState?
    private var connection: WorkspaceConnection?
    private var billingCheck: WorkspaceConnection?
    private var billingAttempts: [UUID: BillingAttempt] = [:]
    private var checkingBilling = Set<UUID>()
    private var billingAfterLogin = Set<UUID>()
    private var billingResume: AnyCancellable?
    private var portraitRecovery: WorkspaceConnection?
    private var attemptedPortraits = Set<UUID>()
    private var observers = Set<AnyCancellable>()
    private var snapshotObserver: AnyCancellable?
    private var lastAccounts: [WorkspaceAccountItem]?
    private var accountPhotos = [URL: Data]()
    private var photoLoads = [URL: Task<Void, Never>]()
    private var lastSnapshot: UsagePresentation?
    private var openRequest = UUID()

    init(model: AppModel, executable: URL = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/Switchly.app/Contents/MacOS/AccountBrowser"),
         defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.model = model
        self.executable = executable
        model.remote.onChange = { [weak self] in self?.updateSettings() }
        model.checkBilling = { [weak self] manual in self?.checkBilling(manual: manual) }
        model.billingLoginChanged = { [weak self] profile in
            guard let self else { return }
            if checkingBilling.remove(profile) != nil, checkingBilling.isEmpty {
                billingCheck?.close()
                billingCheck = nil
            }
            billingAttempts[profile] = nil
            self.model.setBillingProgress(nil, profile: profile)
            billingAfterLogin.insert(profile)
            checkBilling(manual: false, afterLogin: true)
        }
    }

    func requestInitialAccess(trusted: () -> Bool = { AXIsProcessTrusted() }, prompt: () -> Void = {
        _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    }) {
        let key = "requestedDesktopAccessibility"
        let enabled = defaults.bool(forKey: "remoteDesktopAnswers") || defaults.bool(forKey: "remoteDesktopTasks")
        let requested = defaults.bool(forKey: key)
        guard !requested || enabled else { return }
        let granted = trusted()
        if enabled { NSLog("Switchly desktop controls: %@", granted ? "available" : "needs authorization") }
        if !requested {
            defaults.set(true, forKey: key)
            if !granted { prompt() }
        }
    }

    func showSettings() throws { try present(WorkspaceDisplayCommand(kind: "settings")) }
    func showStats() throws { try present(WorkspaceDisplayCommand(kind: "stats")) }

    func retireWebsite(profile: UUID) {
        billingAttempts[profile] = nil
        billingAfterLogin.remove(profile)
        model.setBillingProgress(nil, profile: profile)
        if checkingBilling.contains(profile) {
            billingCheck?.close()
            billingCheck = nil
            for pending in checkingBilling { model.setBillingProgress(nil, profile: pending) }
            checkingBilling.removeAll()
        }
        if portraitRecovery != nil, attemptedPortraits.contains(profile) {
            portraitRecovery?.close()
            portraitRecovery = nil
            attemptedPortraits.subtract(model.missingWebPortraits)
            restoreMissingPortraits()
        }
        if connection != nil { updateAccounts() }
    }

    private func finishBilling(_ profile: UUID, issue: BillingStatus?) {
        billingAttempts[profile] = BillingAttempt(issue: issue, previous: billingAttempts[profile])
        model.setBillingProgress(issue, profile: profile)
    }

    private func checkBilling(manual: Bool, afterLogin: Bool = false) {
        guard billingCheck == nil, authorizations.isEmpty else { return }
        if afterLogin && billingAfterLogin.isEmpty { return }
        if model.busy {
            if !billingAfterLogin.isEmpty {
                billingResume = model.$busy.first(where: { !$0 }).receive(on: RunLoop.main).sink { [weak self] _ in
                    self?.checkBilling(manual: false, afterLogin: true)
                }
            }
            return
        }
        let now = Date()
        let profiles = model.billingProfiles(at: now, manual: manual).filter { profile in
            (!afterLogin || billingAfterLogin.contains(profile)) && (billingAttempts[profile]?.canRetry(at: now, manual: manual) ?? true)
        }
        billingAfterLogin.removeAll()
        guard !profiles.isEmpty else { return }
        let args = ["--check-billing"] + profiles.map(\.uuidString)
        billingCheck = try? WorkspaceConnection(executable: executable, arguments: args, onReply: { [weak self] process, event in
            guard let self, billingCheck?.process === process, event.kind == "billing",
                  let profile = event.profile, checkingBilling.remove(profile) != nil else { return }
            finishBilling(profile, issue: model.receivedBilling(event, profile: profile))
        }, onExit: { [weak self] process in
            guard let self, billingCheck?.process === process else { return }
            billingCheck = nil
            for profile in checkingBilling { finishBilling(profile, issue: .unconfirmed) }
            checkingBilling.removeAll()
            checkBilling(manual: false, afterLogin: true)
        })
        if billingCheck != nil {
            checkingBilling = Set(profiles)
            for profile in profiles { model.setBillingProgress(.checking, profile: profile) }
        } else {
            for profile in profiles { finishBilling(profile, issue: .unconfirmed) }
        }
    }

    func restoreMissingPortraits() {
        if defaults.bool(forKey: "hideAccountAddresses") {
            if portraitRecovery != nil { attemptedPortraits.subtract(model.missingWebPortraits) }
            portraitRecovery?.close()
            portraitRecovery = nil
            return
        }
        let profiles = model.missingWebPortraits.filter { !attemptedPortraits.contains($0) }
        guard !profiles.isEmpty, portraitRecovery == nil else { return }
        let args = ["--restore-portraits"] + profiles.map(\.uuidString)
        portraitRecovery = try? WorkspaceConnection(executable: executable, arguments: args, onReply: { [weak self] process, event in
            guard let self, portraitRecovery?.process === process, event.kind == "avatar",
                  let profile = event.profile, profiles.contains(profile), model.missingWebPortraits.contains(profile) else { return }
            model.receivedWebAvatar(event.avatar, badge: event.badge, email: event.email, profile: profile)
        }, onExit: { [weak self] process in
            if self?.portraitRecovery?.process === process { self?.portraitRecovery = nil }
        })
        if portraitRecovery != nil { attemptedPortraits.formUnion(profiles) }
    }

    func showWebEnrollment(flow: UUID, profile: UUID) throws {
        try present(WorkspaceDisplayCommand(kind: "enrollWeb", flow: flow, profile: profile, title: "添加账号"))
    }

    func showAuthorization(flow: UUID, profile: UUID, account: Int?, title: String, url: URL) throws {
        try present(WorkspaceDisplayCommand(kind: "authorize", flow: flow, account: account,
                                            profile: profile, title: title, url: url))
    }

    func endAuthorization(flow: UUID, profile: UUID, succeeded: Bool, account: Int?, onRelease: @escaping () -> Void) {
        guard let auth = authorizations[flow], auth.profile == profile else { onRelease(); return }
        authorizations[flow]?.onRelease = onRelease
        guard let channel = connection, channel.process === auth.process else { return }
        if account != nil { updateAccounts() }
        channel.send(WorkspaceDisplayCommand(kind: "endAuthorization", flow: flow, account: account, profile: profile,
                                             afterAuthorization: succeeded)) { [weak self] in
            if self?.connection === channel { self?.disconnect() }
        }
    }

    func showWebsite(profile: UUID, account: Int, url: URL, afterAuthorization: Bool) throws {
        guard let item = model.workspaceAccounts.first(where: { $0.id == account && $0.profile == profile }) else { return }
        try present(WorkspaceDisplayCommand(kind: "web", profile: profile, title: item.title,
                                            url: url, afterAuthorization: afterAuthorization))
    }

    private func present(_ command: WorkspaceDisplayCommand, retry: Bool = true) throws {
        if connection?.process.isRunning != true {
            disconnect()
            let channel = try WorkspaceConnection(executable: executable, onReply: { [weak self] process, event in
                guard let self, connection?.process === process else { return }
                receive(event)
            }, onExit: { [weak self] process in
                guard let self else { return }
                if connection?.process === process { disconnect() }
                for (flow, auth) in authorizations where auth.process === process {
                    release(flow)
                }
            })
            connection = channel
            model.$slots.combineLatest(model.$currentSlot, model.$isSwitching)
                .receive(on: RunLoop.main).sink { [weak self] _ in self?.updateAccounts() }.store(in: &observers)
            model.$busy.combineLatest(model.$removalNotice, model.updater.$state)
                .receive(on: RunLoop.main).sink { [weak self] _ in self?.updateSettings() }.store(in: &observers)
            model.$refreshing.combineLatest(model.$busy)
                .receive(on: RunLoop.main).sink { [weak self] _ in
                    if self?.snapshotObserver != nil { self?.updateSnapshot() }
                }.store(in: &observers)
            Timer.publish(every: 3, tolerance: 0.5, on: .main, in: .common).autoconnect()
                .sink { [weak self] _ in
                    guard let self, let remote = lastSettings?.remote,
                          remote.desktopTasksEnabled || remote.desktopAnswersEnabled else { return }
                    if remote.accessibilityTrusted != AXIsProcessTrusted() { updateSettings() }
                }.store(in: &observers)
            NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
                .receive(on: RunLoop.main).sink { [weak self] _ in
                    self?.updateSettings()
                    self?.updateAccounts()
                }.store(in: &observers)
        }
        updateSettings()
        updateAccounts()
        if command.kind == "stats", authorizations.isEmpty { setStatsVisible(true) }
        let request = UUID()
        openRequest = request
        guard let channel = connection else { return }
        let isAuthorization = command.kind == "enrollWeb" || command.kind == "authorize"
        if isAuthorization, let flow = command.flow, let profile = command.profile {
            authorizations[flow] = Authorization(profile: profile, process: channel.process)
        }
        channel.send(command) { [weak self] in
            if isAuthorization {
                if self?.connection === channel { self?.disconnect() }
                return
            }
            guard let self, openRequest == request else { return }
            disconnect()
            guard retry else { model.workspaceFailed(); return }
            do { try present(command, retry: false) } catch { model.workspaceFailed() }
        }
    }

    private func receive(_ event: WorkspaceReply) {
        switch event.kind {
        case "pairWatch":
            model.remote.pairWatch(host: event.relayHost ?? "", token: event.relayToken ?? "", code: event.watchCode ?? "")
        case "approveWatch":
            if let digits = event.watchCode { model.remote.approveWatch(digits) }
        case "remotePair":
            model.remote.pair(host: event.relayHost ?? "", token: event.relayToken ?? "", replacing: event.remoteDevice)
        case "remoteRevealRelayFile":
            model.remote.revealRelayFile()
        case "remoteRevoke":
            model.remote.revoke(event.remoteDevice)
        case "remoteRename":
            if let id = event.remoteDevice, let name = event.deviceName { model.remote.rename(id, name: name) }
        case "remoteTasks":
            if let enabled = event.desktopTasksEnabled { model.remote.setDesktopTasks(enabled) }
        case "remoteAnswers":
            if let enabled = event.desktopAnswersEnabled { model.remote.setDesktopAnswers(enabled) }
        case "setLoginItem":
            if let enabled = event.loginItemEnabled { loginItem.setEnabled(enabled) }
            updateSettings()
        case "refreshLoginItem":
            loginItem.refresh()
            updateSettings()
        case "showLoginItems":
            loginItem.openSettings()
        case "verificationBackup":
            guard let request = event.backup, let channel = connection else { return }
            model.handleVerificationBackup(request, showingOwnerCheck: { [weak self, weak channel] showing in
                guard let channel, self?.connection === channel, channel.process.isRunning,
                      let helper = NSRunningApplication(processIdentifier: channel.process.processIdentifier) else { return }
                if showing {
                    NSRunningApplication.current.activate(from: helper, options: [])
                } else if NSRunningApplication.current.isActive {
                    NSApp.yieldActivation(to: helper)
                    helper.activate(from: .current, options: [.activateAllWindows])
                }
            }) { [weak self, weak channel] result in
                guard let channel, self?.connection === channel else { return }
                channel.send(WorkspaceDisplayCommand(kind: "verificationBackup", backup: result))
            }
        case "authenticator":
            guard let request = event.authenticator, let channel = connection else { return }
            model.handleAuthenticator(request) { [weak self, weak channel] result in
                guard let channel, self?.connection === channel else { return }
                channel.send(WorkspaceDisplayCommand(kind: "authenticator", authenticator: result))
            }
        case "setPreference":
            guard let change = event.setting else { return }
            var preferences = WorkspaceSettingsPreferences(defaults: defaults)
            preferences.apply(change, savingTo: defaults)
            if case .switchOnQuotaStop = change { model.updateQuotaWatcher() }
            if case .automaticallyCheckUpdates = change { model.updater.scheduleChecks() }
            updateSettings()
            updateAccounts()
        case "showAccessibility":
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                NSWorkspace.shared.open(url)
            }
        case "checkForUpdates":
            model.updater.check()
        case "installUpdate":
            if !model.busy { model.updater.install() }
        case "removeAccount":
            if let id = event.account, lastAccounts?.contains(where: { $0.id == id }) == true {
                model.removeAccount(id)
                updateSettings()
                updateAccounts()
            }
        case "addAccount":
            model.addAccount()
        case "webEnrollmentReady":
            guard let flow = event.flow, let auth = authorizations[flow], auth.profile == event.profile else { return }
            model.webEnrollmentReady(flow: flow, profile: auth.profile, email: event.email)
        case "cancelAuthorization", "authorizationEnded":
            guard let flow = event.flow, let auth = authorizations[flow], auth.profile == event.profile else { return }
            if event.kind == "authorizationEnded" { release(flow) }
            else { model.cancelWorkspaceAuthorization(flow: flow) }
        case "openAccount":
            if let id = event.account { model.openAccountWebsite(id) }
        case "dashboardTab":
            if let tab = event.dashboardTab { dashboard.showTab(tab) }
        case "visibility":
            if let visible = event.visible { setStatsVisible(visible) }
        case "refresh":
            if snapshotObserver != nil { dashboard.refreshVisible(model: model) }
        case "status":
            if let profile = event.profile, let status = event.status { model.receivedWebStatus(status, profile: profile) }
        case "invalidateWebLogin":
            if let profile = event.profile, let previous = event.status {
                model.invalidateWebLogin(profile: profile, previously: previous)
            }
        case "checkedWebIdentity":
            if let profile = event.profile, let email = event.email {
                model.receivedCheckedWebIdentity(email, profile: profile)
            }
        case "avatar":
            if let profile = event.profile {
                model.receivedWebAvatar(event.avatar, badge: event.badge, email: event.email, profile: profile)
            }
        default: break
        }
    }

    private func release(_ flow: UUID) {
        guard let auth = authorizations.removeValue(forKey: flow) else { return }
        if let action = auth.onRelease { action() }
        else { model.cancelWorkspaceAuthorization(flow: flow) }
        checkBilling(manual: false, afterLogin: true)
    }

    private func updateSettings() {
        guard let connection else { return }
        let state = SettingsState(preferences: WorkspaceSettingsPreferences(defaults: defaults),
                                  busy: model.busy, removalNotice: model.removalNotice, update: model.updater.state,
                                  remote: model.remote.settingsState(), loginItem: loginItem.state)
        guard state != lastSettings else { return }
        connection.send(WorkspaceDisplayCommand(kind: "settingsState", preferences: state.preferences,
                                               settingsBusy: state.busy, removalNotice: state.removalNotice,
                                               update: state.update, remote: state.remote, loginItem: state.loginItem))
        lastSettings = state
    }

    private func updateAccounts() {
        let hidden = defaults.bool(forKey: "hideAccountAddresses")
        var accounts = model.workspaceAccounts(hideAddresses: hidden)
        let urls = Dictionary(uniqueKeysWithValues: model.slots.compactMap { slot in
            hidden ? nil : slot.avatarURL.map { (slot.id, $0) }
        })
        let visible = Set(urls.values)
        accountPhotos = accountPhotos.filter { visible.contains($0.key) }
        for key in Array(photoLoads.keys) where !visible.contains(key) {
            photoLoads.removeValue(forKey: key)?.cancel()
        }
        for i in accounts.indices {
            guard let url = urls[accounts[i].id] else { continue }
            accounts[i].photo = accountPhotos[url]
            if accounts[i].photo == nil, photoLoads[url] == nil {
                photoLoads[url] = Task { [weak self] in
                    let image = await AccountAvatars.shared.image(for: url)
                    guard !Task.isCancelled, let self else { return }
                    photoLoads.removeValue(forKey: url)
                    if let cg = image?.cgImage(forProposedRect: nil, context: nil, hints: nil),
                       let png = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) {
                        accountPhotos[url] = png
                        updateAccounts()
                    }
                }
            }
        }
        if accounts != lastAccounts {
            lastAccounts = accounts
            connection?.send(WorkspaceDisplayCommand(kind: "accounts", accounts: accounts))
        }
        if snapshotObserver != nil {
            dashboard.configure(model.usageTargets, isSwitching: model.isSwitching)
            updateSnapshot()
        }
    }

    private func setStatsVisible(_ visible: Bool) {
        if visible {
            guard snapshotObserver == nil else { return }
            dashboard.open(targets: model.usageTargets, isSwitching: model.isSwitching)
            snapshotObserver = dashboard.objectWillChange.debounce(for: .milliseconds(60), scheduler: RunLoop.main)
                .sink { [weak self] _ in self?.updateSnapshot() }
            updateSnapshot()
        } else if snapshotObserver != nil {
            snapshotObserver = nil
            dashboard.stop()
            lastSnapshot = nil
        }
    }

    private func updateSnapshot() {
        let snapshot = dashboard.presentation(model: model)
        if lastSnapshot != snapshot {
            // Speed updates arrive much more often than the session list changes.
            var update = snapshot
            if lastSnapshot?.sessions == snapshot.sessions { update.sessions = nil }
            lastSnapshot = snapshot
            connection?.send(WorkspaceDisplayCommand(kind: "snapshot", snapshot: update))
        }
    }

    private func disconnect() {
        model.cancelVerificationExport()
        setStatsVisible(false)
        observers.removeAll()
        connection?.close()
        connection = nil
        lastAccounts = nil
        lastSettings = nil
        photoLoads.values.forEach { $0.cancel() }
        photoLoads.removeAll()
        accountPhotos.removeAll()
    }
}

private final class WorkspaceConnection {
    private static let maximumReplyBytes = ((WorkspaceBackupRequest.maximumFileBytes + 2) / 3) * 4 + 8192
    let process: Process
    private let writer: FileHandle
    private let queue = DispatchQueue(label: "local.gpt20x.workspace.write")

    init(executable: URL, arguments: [String] = ["--workspace"], onReply: @escaping @MainActor @Sendable (Process, WorkspaceReply) -> Void,
         onExit: @escaping @MainActor @Sendable (Process) -> Void) throws {
        let input = Pipe(), output = Pipe(), child = Process()
        process = child
        writer = input.fileHandleForWriting
        guard fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1) == 0 else { throw POSIXError(.EPIPE) }
        child.executableURL = executable
        child.arguments = arguments
        child.standardInput = input.fileHandleForReading
        child.standardOutput = output.fileHandleForWriting
        child.standardError = FileHandle.nullDevice
        try child.run()
        try? input.fileHandleForReading.close()
        try? output.fileHandleForWriting.close()
        let reader = output.fileHandleForReading
        DispatchQueue.global(qos: .utility).async {
            var line = Data()
            var buffer = [UInt8](repeating: 0, count: 8192)
            while true {
                let count = Darwin.read(reader.fileDescriptor, &buffer, buffer.count)
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { break }
                for byte in buffer.prefix(count) {
                    if byte == 10 {
                        if line.count <= WorkspaceConnection.maximumReplyBytes,
                           let event = try? JSONDecoder().decode(WorkspaceReply.self, from: line),
                           line.count <= 8192 || event.kind == "verificationBackup" {
                            DispatchQueue.main.async { onReply(child, event) }
                        }
                        line.removeAll(keepingCapacity: true)
                    } else if line.count <= WorkspaceConnection.maximumReplyBytes { line.append(byte) }
                }
            }
            try? reader.close()
            child.waitUntilExit()
            DispatchQueue.main.async { onExit(child) }
        }
    }

    func send(_ command: WorkspaceDisplayCommand, onFailure: (@MainActor @Sendable () -> Void)? = nil) {
        queue.async { [writer] in
            do {
                var bytes = try JSONEncoder().encode(command)
                bytes.append(10)
                try writer.write(contentsOf: bytes)
            } catch {
                if let onFailure { DispatchQueue.main.async { onFailure() } }
            }
        }
    }

    func close() { queue.async { [writer] in try? writer.close() } }
}
