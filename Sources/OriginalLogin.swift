import Foundation

/// Observes the original local Codex/Work account. Sign-in and tokens stay in the official backend.
/// The light check reads file metadata only. A periodic identity check also covers Keychain
/// storage, where signing in may not touch auth.json at all.
@MainActor
final class OriginalLoginObserver {
    typealias Report = @MainActor (CodexAccountSnapshot) -> Void
    typealias ReportError = @MainActor (Error) -> Void

    private let accounts: CodexAccounts
    private let home: URL
    private let onSnapshot: Report
    private let onError: ReportError
    private let uptime: @MainActor () -> TimeInterval
    private var timer: Timer?
    private var pending: Task<Void, Never>?
    private var generation = UUID()
    private var pendingForce = false
    private var lastStamp: LoginFileStamp?
    private var lastProbe = -Double.infinity
    private var lastIdentity: ObservedLoginIdentity?
    private var consecutiveFailures = 0
    private var nextRetry: TimeInterval?
    private var panelVisible = false

    init(accounts: CodexAccounts, home: URL? = nil,
         uptime: @escaping @MainActor () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
         onSnapshot: @escaping Report,
         onError: @escaping ReportError = { _ in }) {
        self.accounts = accounts
        self.home = home ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex", isDirectory: true)
        self.onSnapshot = onSnapshot
        self.onError = onError
        self.uptime = uptime
    }

    func start() {
        guard timer == nil else { return }
        let ticker = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.checkIfChanged() }
        }
        ticker.tolerance = 0.4
        RunLoop.main.add(ticker, forMode: .common)
        timer = ticker
        checkNow()
    }

    /// A user-initiated check reports the current identity even if it has not changed.
    func checkNow() { enqueue(force: true) }

    /// Keep account changes responsive while the menu is open. Quota is fetched
    /// when the identity or its saved login changes, or a full refresh is requested.
    func setPanelVisible(_ visible: Bool) {
        guard panelVisible != visible else { return }
        panelVisible = visible
        if visible, timer != nil { checkIfChanged() }
    }

    func stop() {
        generation = UUID()
        timer?.invalidate()
        timer = nil
        pending?.cancel()
        pending = nil
        pendingForce = false
        lastStamp = nil
        lastProbe = -Double.infinity
        lastIdentity = nil
        consecutiveFailures = 0
        nextRetry = nil
        panelVisible = false
    }

    func checkIfChanged() {
        let now = uptime()
        let stamp = LoginFileStamp(home: home)
        let due = nextRetry.map { now >= $0 } ?? (now - lastProbe >= (panelVisible ? 4 : 90))
        if stamp != lastStamp || due {
            enqueue(force: false)
        }
    }

    private func enqueue(force: Bool) {
        if pending != nil {
            pendingForce = pendingForce || force
            return
        }
        let stamp = LoginFileStamp(home: home)
        let loginFileChanged = stamp != lastStamp
        lastStamp = stamp
        lastProbe = uptime()
        let ticket = generation
        pending = Task { [weak self] in
            guard let self else { return }
            do {
                let previous = lastIdentity
                let report = loginFileChanged || force || consecutiveFailures > 0
                let probe: (identity: CodexAccountSnapshot, details: CodexAccountSnapshot?)
                do {
                    probe = try await accounts.probeOriginal(home: home) { report || previous != ObservedLoginIdentity($0) }
                } catch CodexAccountError.notChatGPT {
                    let off = CodexAccountSnapshot.signedOut()
                    probe = (off, report || previous != ObservedLoginIdentity(off) ? off : nil)
                }
                try Task.checkCancellation()
                if generation == ticket, LoginFileStamp(home: home) == stamp, let snapshot = probe.details {
                    lastIdentity = ObservedLoginIdentity(probe.identity)
                    consecutiveFailures = 0
                    nextRetry = nil
                    onSnapshot(snapshot)
                }
            } catch {
                if generation == ticket, !Task.isCancelled {
                    consecutiveFailures = min(consecutiveFailures + 1, 5)
                    let backoff = [3, 6, 12, 24, 48][consecutiveFailures - 1]
                    nextRetry = uptime() + TimeInterval(backoff)
                    onError(error)
                }
            }
            guard generation == ticket else { return }
            pending = nil
            let mustReport = pendingForce
            pendingForce = false
            if mustReport {
                enqueue(force: true)
            } else if LoginFileStamp(home: home) != stamp {
                checkIfChanged()
            }
        }
    }

}

private struct LoginFileStamp: Equatable {
    let inode: UInt64?
    let modified: Date?
    let size: UInt64?

    init(home: URL) {
        let attributes = try? FileManager.default.attributesOfItem(atPath: home.appendingPathComponent("auth.json").path)
        inode = (attributes?[.systemFileNumber] as? NSNumber)?.uint64Value
        modified = attributes?[.modificationDate] as? Date
        size = (attributes?[.size] as? NSNumber)?.uint64Value
    }
}

private struct ObservedLoginIdentity: Equatable {
    let signedIn: Bool
    let userID: String?
    let accountID: String?
    let email: String?
    let plan: String?

    init(_ value: CodexAccountSnapshot) {
        signedIn = value.signedIn
        userID = value.userID
        accountID = value.accountID
        email = value.email?.lowercased()
        plan = value.plan
    }
}
