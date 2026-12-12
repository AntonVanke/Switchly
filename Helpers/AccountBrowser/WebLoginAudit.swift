import Combine
import WebKit

@MainActor
final class WebLoginAudit: ObservableObject {
    enum Outcome { case online, needsLogin, mismatch, unconfirmed }

    private struct Entry: Equatable {
        let id: Int
        let profile: UUID?
        let email: String?
        let hadLogin: Bool

        init(_ account: WorkspaceAccountItem) {
            id = account.id
            profile = account.profile
            email = account.email?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            hadLogin = account.wasSignedIn || account.status == .signedIn
        }

        func identifies(_ current: Entry) -> Bool {
            id == current.id && profile == current.profile && email == current.email
        }
    }

    private enum Attempt { case initial, followUp, explicit }

    @Published private(set) var results: [Int: Outcome] = [:]
    @Published private(set) var reasons: [Int: String] = [:]
    @Published private(set) var running = false
    @Published private(set) var total = 0
    @Published private(set) var hasRun = false
    var completed: Int { results.count }

    var didCheck: ((Int, UUID, WebSignInStatus?, String?, Outcome) -> Void)?
    var activityChanged: (() -> Void)?
    var isAuthorizing: (UUID) -> Bool = { _ in false }
    private var roster: [Int: Entry] = [:]
    private var pending: [(entry: Entry, attempt: Attempt)] = []
    private var followUps: [Entry] = []
    private var active: [Int: (UUID, BackgroundWebCheck)] = [:]
    private let timeout: Duration
    private let loadPage: (UUID, WKWebView) -> Void

    init(timeout: Duration = .seconds(25), loadPage: @escaping (UUID, WKWebView) -> Void = { _, web in
        let request = URLRequest(url: URL(string: "https://chatgpt.com/settings/account")!, cachePolicy: .reloadIgnoringLocalCacheData)
        web.load(request)
    }) { self.timeout = timeout; self.loadPage = loadPage }

    func start(_ accounts: [WorkspaceAccountItem]) {
        stop()
        results = [:]
        reasons = [:]
        let entries = accounts.map(Entry.init)
        pending = entries.map { ($0, .initial) }
        roster = Dictionary(uniqueKeysWithValues: entries.map { ($0.id, $0) })
        total = roster.count
        hasRun = true
        advance()
    }

    func retry(_ account: WorkspaceAccountItem) {
        let entry = Entry(account)
        cancelCheck(for: entry.id)
        roster[entry.id] = entry
        total = roster.count
        results.removeValue(forKey: entry.id)
        reasons.removeValue(forKey: entry.id)
        pending.append((entry, .explicit))
        hasRun = true
        advance()
    }

    func reconcile(_ list: [WorkspaceAccountItem]) {
        let current = Dictionary(uniqueKeysWithValues: list.map { ($0.id, Entry($0)) })
        for old in Array(roster.values) {
            if let now = current[old.id], old.identifies(now) { continue }
            cancelCheck(for: old.id)
            roster.removeValue(forKey: old.id)
            results.removeValue(forKey: old.id)
            reasons.removeValue(forKey: old.id)
            if let now = current[old.id], now.email == old.email, now.profile != old.profile {
                roster[now.id] = now
                pending.append((now, .explicit))
            }
        }
        total = roster.count
        advance()
    }

    func refreshAfterLoginChange(_ account: WorkspaceAccountItem) {
        guard let prior = roster[account.id], prior.identifies(Entry(account)) else { return }
        retry(account)
    }

    func authorizationStarted(for profile: UUID) {
        for entry in roster.values where entry.profile == profile {
            cancelCheck(for: entry.id)
            results[entry.id] = .unconfirmed
            reasons[entry.id] = "正在授权"
        }
        advance()
    }

    func stop() {
        pending.removeAll()
        followUps.removeAll()
        for (_, check) in active.values { check.cancel() }
        active.removeAll()
        if running { running = false; activityChanged?() }
    }

    private func cancelCheck(for id: Int) {
        active.removeValue(forKey: id)?.1.cancel()
        pending.removeAll { $0.entry.id == id }
        followUps.removeAll { $0.id == id }
    }

    private func advance() {
        while active.count < 2 {
            if pending.isEmpty {
                guard active.isEmpty, !followUps.isEmpty else { break }
                pending = followUps.map { ($0, .followUp) }
                followUps.removeAll()
            }
            let (entry, attempt) = pending.removeFirst()
            guard let profile = entry.profile else {
                results[entry.id] = .needsLogin
                continue
            }
            if isAuthorizing(profile) {
                results[entry.id] = .unconfirmed
                reasons[entry.id] = "正在授权"
                continue
            }
            let id = UUID()
            var seenEmail: String?
            var issue: String?
            var transient = false
            let budget = attempt == .followUp ? timeout + min(.seconds(10), timeout / 2) : timeout
            let probe = BackgroundWebCheck(profile: profile, initial: entry.hadLogin ? .signedIn : .unknown, timeout: budget,
                loadPage: { [loadPage] in loadPage(profile, $0) }) { [weak self] status in
                guard let self, active[entry.id]?.0 == id else { return }
                active.removeValue(forKey: entry.id)
                if attempt == .initial, transient, status == nil {
                    followUps.append(entry)
                    advance()
                    return
                }
                let outcome: Outcome
                switch status {
                case .signedOut, .expired: outcome = .needsLogin
                case .signedIn:
                    if let email = entry.email, !email.isEmpty, let seenEmail {
                        outcome = email == seenEmail.lowercased() ? .online : .mismatch
                    } else {
                        outcome = .unconfirmed
                        if entry.email?.isEmpty != false { issue = "账号记录缺少邮箱" }
                    }
                case nil, .unknown, .failed:
                    outcome = .unconfirmed
                    if status == .failed { issue = "网页登录页返回错误" }
                }
                if outcome == .unconfirmed { reasons[entry.id] = issue ?? "未识别网页登录状态" }
                results[entry.id] = outcome
                didCheck?(entry.id, profile, status, seenEmail, outcome)
                advance()
            }
            probe.onAccountEmail = { seenEmail = $0 }
            probe.onIssue = { message, canRetry in issue = message; transient = canRetry }
            active[entry.id] = (id, probe)
            probe.start()
        }
        let inProgress = !active.isEmpty
        if inProgress != running { running = inProgress; activityChanged?() }
    }
}
