import CryptoKit
import Foundation

struct QuotaRecord: Codable {
    var remaining: Int
    var minutes: Int?
    var resetsAt: Date?
}

struct BrowserAppearance: Codable, Equatable {
    let photo: URL?
    let badge: WebAvatarBadge?
    var mismatched = false
}

struct BillingAttempt {
    let finishedAt: Date
    let issue: BillingStatus?
    let offlineFailures: Int

    init(issue: BillingStatus?, previous: BillingAttempt? = nil, now: Date = .now) {
        finishedAt = now
        self.issue = issue
        offlineFailures = issue == .offline ? (previous?.offlineFailures ?? 0) + 1 : 0
    }

    func canRetry(at now: Date, manual: Bool) -> Bool {
        if issue == .login || issue == .mismatch { return false }
        let elapsed = now.timeIntervalSince(finishedAt)
        if manual { return elapsed >= 60 }
        if offlineFailures == 1 { return elapsed >= 15 * 60 }
        if offlineFailures == 2 { return elapsed >= 3600 }
        return elapsed >= 6 * 3600
    }
}

struct AccountRecord: Codable {
    var email: String?
    var plan: String?
    var signedIn: Bool
    var first: QuotaRecord?
    var second: QuotaRecord?
    var allowed: Bool?
    var updated: Date
    var error: String?
    var accountID: String? = nil
    var userID: String? = nil
    var avatarURL: URL? = nil
    var browserProfileID: UUID? = nil
    var authenticatorID: UUID? = nil
    var browserAvatarURL: URL? = nil
    var webAvatarBadge: WebAvatarBadge? = nil
    var browserAppearance: BrowserAppearance? = nil
    var browserStatus: WebSignInStatus? = nil
    var browserWasSignedIn: Bool? = nil
    var subscriptionDate: SubscriptionDateRecord? = nil
    var billingPeriod: BillingPeriod? = nil
    var billingCheckedAt: Date? = nil
    var quotaUpdated: Date? = nil
    // Keep the provider's paid-through instant independent of a user-entered calendar day.
    var subscriptionActiveUntil: Date? = nil
    var subscriptionCheckedAt: Date? = nil
    var subscriptionIssuedAt: Date? = nil
    var resetCredits: CodexResetCredits? = nil
    var spendRestricted: Bool? = nil

    var quotaTimestamp: Date? { (first != nil || second != nil) ? quotaUpdated ?? updated : nil }
    private var signedInAppearance: BrowserAppearance? { webStatus == .signedIn ? browserAppearance : nil }
    var displayAvatarURL: URL? { avatarURL ?? browserAvatarURL ?? signedInAppearance?.photo }
    var displayAvatarBadge: WebAvatarBadge? { webAvatarBadge ?? signedInAppearance?.badge }
    var webStatus: WebSignInStatus { browserStatus ?? (browserProfileID == nil ? .signedOut : .unknown) }
}

/// Stable account identifiers and independently authorized Codex profile directories are
/// separate namespaces. A historical original-window login may have no profile at all.
struct WorkspaceState: Codable {
    var accounts: [Int: AccountRecord] = [:]
    private var accountOrder: [Int] = []
    private(set) var pinnedAccounts: Set<Int> = []
    var orderedAccounts: [Int] {
        var remaining = Set(accounts.keys)
        let ordered = accountOrder.filter { remaining.remove($0) != nil } + remaining.sorted()
        return ordered.filter(pinnedAccounts.contains) + ordered.filter { !pinnedAccounts.contains($0) }
    }

    mutating func setPinned(_ pinned: Bool, id: Int) {
        guard accounts[id] != nil else { return }
        if pinned { pinnedAccounts.insert(id) } else { pinnedAccounts.remove(id) }
    }

    mutating func moveAccount(_ id: Int, to target: Int) {
        var order = orderedAccounts
        guard id != target, pinnedAccounts.contains(id) == pinnedAccounts.contains(target),
              let source = order.firstIndex(of: id), let destination = order.firstIndex(of: target) else { return }
        order.remove(at: source)
        order.insert(id, at: destination)
        accountOrder = order
    }
    var lastOpened: Int?
    var selection: Int?
    private(set) var originalSlot: Int?
    private var webStatusHost: UUID?
    fileprivate var profileBindings: [Int: Int] = [:]
    private var retiredProfiles: Set<Int> = []
    private var removedIdentities = Set<AccountIdentity>()
    private var retiredAccountIDs = Set<Int>()
    private var previousProfiles: [Int: Set<Int>] = [:]
    var pendingProfileRemovals = Set<Int>()
    var pendingWebsiteRemovals = Set<UUID>()
    var pendingAuthenticatorRemovals = Set<UUID>()

    init(accounts: [Int: AccountRecord] = [:], lastOpened: Int? = nil, selection: Int? = nil,
         originalSlot: Int? = nil, profileBindings: [Int: Int] = [:]) {
        self.accounts = accounts
        self.lastOpened = lastOpened
        self.selection = selection
        self.originalSlot = originalSlot
        self.profileBindings = profileBindings
    }

    private enum CodingKeys: String, CodingKey {
        case accounts, lastOpened, selection, originalSlot, profileBindings, retiredProfiles
        case accountOrder, pinnedAccounts
        case removedIdentities, retiredAccountIDs, previousProfiles, pendingProfileRemovals, pendingWebsiteRemovals
        case mainIsFirst, originalLoginHistory, pendingAuthenticatorRemovals, webStatusHost
    }

    init(from decoder: Decoder) throws {
        let data = try decoder.container(keyedBy: CodingKeys.self)
        accounts = try data.decode([Int: AccountRecord].self, forKey: .accounts)
        accountOrder = try data.decodeIfPresent([Int].self, forKey: .accountOrder) ?? []
        pinnedAccounts = try data.decodeIfPresent(Set<Int>.self, forKey: .pinnedAccounts) ?? []
        pinnedAccounts.formIntersection(accounts.keys)
        lastOpened = try data.decodeIfPresent(Int.self, forKey: .lastOpened)
        selection = try data.decodeIfPresent(Int.self, forKey: .selection)
        webStatusHost = try data.decodeIfPresent(UUID.self, forKey: .webStatusHost)
        removedIdentities = try data.decodeIfPresent(Set<AccountIdentity>.self, forKey: .removedIdentities) ?? []
        retiredAccountIDs = try data.decodeIfPresent(Set<Int>.self, forKey: .retiredAccountIDs) ?? []
        previousProfiles = try data.decodeIfPresent([Int: Set<Int>].self, forKey: .previousProfiles) ?? [:]
        pendingProfileRemovals = try data.decodeIfPresent(Set<Int>.self, forKey: .pendingProfileRemovals) ?? []
        pendingWebsiteRemovals = try data.decodeIfPresent(Set<UUID>.self, forKey: .pendingWebsiteRemovals) ?? []
        pendingAuthenticatorRemovals = try data.decodeIfPresent(Set<UUID>.self, forKey: .pendingAuthenticatorRemovals) ?? []
        if let bindings = try data.decodeIfPresent([Int: Int].self, forKey: .profileBindings) {
            profileBindings = bindings
            originalSlot = try data.decodeIfPresent(Int.self, forKey: .originalSlot)
            retiredProfiles = try data.decodeIfPresent(Set<Int>.self, forKey: .retiredProfiles) ?? []
        } else {
            struct LegacyHistory: Decodable {
                let activeSlot: Int?
                let originalOnlySlots: Set<Int>
            }
            let history = try data.decodeIfPresent(LegacyHistory.self, forKey: .originalLoginHistory)
            let first = try data.decodeIfPresent(Bool.self, forKey: .mainIsFirst) ?? false
            originalSlot = history == nil && first && accounts[1]?.signedIn == true ? 1 : history?.activeSlot
            let observed = history?.originalOnlySlots ?? (first ? [1] : [])
            for id in accounts.keys where id > 0 && !observed.contains(id) { profileBindings[id] = id }
        }
    }

    func encode(to encoder: Encoder) throws {
        var data = encoder.container(keyedBy: CodingKeys.self)
        try data.encode(accounts, forKey: .accounts)
        if !accountOrder.isEmpty { try data.encode(accountOrder, forKey: .accountOrder) }
        if !pinnedAccounts.isEmpty { try data.encode(pinnedAccounts, forKey: .pinnedAccounts) }
        try data.encodeIfPresent(lastOpened, forKey: .lastOpened)
        try data.encodeIfPresent(selection, forKey: .selection)
        try data.encodeIfPresent(webStatusHost, forKey: .webStatusHost)
        try data.encodeIfPresent(originalSlot, forKey: .originalSlot)
        try data.encode(profileBindings, forKey: .profileBindings)
        try data.encode(retiredProfiles, forKey: .retiredProfiles)
        try data.encode(removedIdentities, forKey: .removedIdentities)
        try data.encode(retiredAccountIDs, forKey: .retiredAccountIDs)
        try data.encode(previousProfiles, forKey: .previousProfiles)
        try data.encode(pendingProfileRemovals, forKey: .pendingProfileRemovals)
        try data.encode(pendingWebsiteRemovals, forKey: .pendingWebsiteRemovals)
        if !pendingAuthenticatorRemovals.isEmpty {
            try data.encode(pendingAuthenticatorRemovals, forKey: .pendingAuthenticatorRemovals)
        }
    }
}

enum OriginalLoginResult: Equatable {
    case added(Int), matched(Int), signedOut, unidentified
}

private struct AccountIdentity: Codable, Hashable {
    let email: String?
    let userID: String?
    let workspaceID: String?

    private static func clean(_ value: String?) -> String? {
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed?.isEmpty == false ? trimmed : nil
    }

    static func normalizedEmail(_ value: String?) -> String? { clean(value)?.lowercased() }

    init(email: String?, userID: String?, workspaceID: String?) {
        self.email = Self.normalizedEmail(email)
        self.userID = Self.clean(userID)
        self.workspaceID = Self.clean(workspaceID)
    }

    var identifiesUser: Bool { email != nil || userID != nil }

    var fingerprint: AccountIdentity {
        func digest(_ value: String?) -> String? {
            value.map { SHA256.hash(data: Data($0.utf8)).map { String(format: "%02x", $0) }.joined() }
        }
        return AccountIdentity(email: digest(email), userID: digest(userID), workspaceID: digest(workspaceID))
    }

    // A workspace alone is shared by members. A stable user ID or email must match too.
    func matchStrength(with other: AccountIdentity) -> Int {
        if let workspaceID, let target = other.workspaceID, workspaceID != target { return 0 }
        let workspaceKnown = workspaceID != nil && other.workspaceID != nil
        if let userID, let target = other.userID {
            return userID == target ? (workspaceKnown ? 4 : 2) : 0
        }
        guard let email, email == other.email else { return 0 }
        return workspaceKnown ? 3 : 1
    }
}

extension AccountRecord {
    var billingStatus: BillingStatus {
        if browserAppearance?.mismatched == true { return .mismatch }
        if browserProfileID == nil || webStatus.requiresLogin { return .login }
        return webStatus == .signedIn ? .pending : .unconfirmed
    }

    var personalPlan: String? {
        guard let plan = plan?.lowercased(), ["go", "plus", "pro", "prolite"].contains(plan) else { return nil }
        return plan
    }

    func currentBillingDay(at now: Date) -> SubscriptionDateRecord? {
        guard let billingPeriod, billingPeriod.plan == personalPlan, let billingCheckedAt,
              billingPeriod.day.date >= Calendar.current.startOfDay(for: now) else { return nil }
        if let until = subscriptionActiveUntil, let checked = subscriptionCheckedAt, checked > billingCheckedAt,
           until >= Calendar.current.startOfDay(for: now),
           !Calendar.current.isDate(until, inSameDayAs: billingPeriod.day.date) { return nil }
        return billingPeriod.day
    }

    func needsBillingDate(at now: Date) -> Bool {
        guard subscriptionDate == nil, personalPlan != nil, currentBillingDay(at: now) == nil else { return false }
        return subscriptionActiveUntil.map { $0 <= now } ?? true
    }

    fileprivate func hasNewerSubscription(than other: Self) -> Bool {
        if let old = subscriptionActiveUntil, old <= other.updated, let next = other.subscriptionActiveUntil,
           next > other.updated, other.subscriptionCheckedAt == nil,
           let issued = other.subscriptionIssuedAt, issued > (subscriptionIssuedAt ?? .distantPast) { return false }
        if subscriptionCheckedAt != other.subscriptionCheckedAt {
            return (subscriptionCheckedAt ?? .distantPast) > (other.subscriptionCheckedAt ?? .distantPast)
        }
        return (subscriptionIssuedAt ?? .distantPast) > (other.subscriptionIssuedAt ?? .distantPast)
    }

    init(snapshot: CodexAccountSnapshot) {
        func quota(_ item: CodexQuotaWindow?) -> QuotaRecord? {
            item.map { QuotaRecord(remaining: $0.remainingPercent, minutes: $0.minutes, resetsAt: $0.resetsAt) }
        }
        self.init(email: snapshot.email, plan: snapshot.plan, signedIn: snapshot.signedIn,
                  first: quota(snapshot.primary), second: quota(snapshot.secondary),
                  allowed: snapshot.ordinaryUsageAllowed, updated: snapshot.fetchedAt, error: snapshot.quotaError,
                  accountID: snapshot.accountID, userID: snapshot.userID, avatarURL: snapshot.avatarURL,
                  quotaUpdated: snapshot.primary == nil && snapshot.secondary == nil ? nil : snapshot.fetchedAt,
                  subscriptionActiveUntil: snapshot.subscriptionActiveUntil,
                  subscriptionCheckedAt: snapshot.subscriptionCheckedAt,
                  subscriptionIssuedAt: snapshot.subscriptionIssuedAt,
                  resetCredits: snapshot.resetCredits, spendRestricted: snapshot.spendRestricted)
    }

    func matches(_ snapshot: CodexAccountSnapshot) -> Bool {
        guard snapshot.signedIn else { return false }
        let previous = AccountIdentity(email: email, userID: userID, workspaceID: accountID)
        let identity = AccountIdentity(email: snapshot.email, userID: snapshot.userID, workspaceID: snapshot.accountID)
        return previous.matchStrength(with: identity) > 0
    }
}

extension WorkspaceState {
    func isOriginalOnly(_ id: Int) -> Bool { accounts[id] != nil && profileID(for: id) == nil }
    func profileID(for id: Int) -> Int? { profileBindings[id] }

    mutating func bindBrowserProfile(_ uuid: UUID, to id: Int) -> Bool {
        guard var account = accounts[id],
              !accounts.contains(where: { $0.key != id && $0.value.browserProfileID == uuid }) else { return false }
        if account.browserProfileID != uuid {
            account.browserProfileID = uuid
            account.browserAvatarURL = nil
            account.webAvatarBadge = nil
            account.browserAppearance = nil
            account.browserStatus = .signedOut
            account.browserWasSignedIn = false
            accounts[id] = account
        }
        return true
    }

    mutating func recordWebStatus(_ status: WebSignInStatus, profile: UUID) -> Bool {
        guard status != .unknown, let id = accounts.first(where: { $0.value.browserProfileID == profile })?.key,
              var account = accounts[id] else { return false }
        guard account.webStatus != status else { return false }
        account.browserStatus = status
        if status.needsAttention { account.browserAppearance = nil }
        if status == .signedIn { account.browserWasSignedIn = true }
        accounts[id] = account
        return true
    }

    mutating func prepareWebStatuses(for host: UUID) -> Bool {
        guard webStatusHost != host else { return false }
        webStatusHost = host
        for id in Array(accounts.keys) where accounts[id]?.browserProfileID != nil {
            accounts[id]?.browserStatus = .unknown
            if accounts[id]?.browserAppearance?.mismatched == true { accounts[id]?.browserAppearance = nil }
        }
        return true
    }

    mutating func invalidateWebLogin(profile: UUID, previously: WebSignInStatus) -> Bool {
        guard previously.requiresLogin,
              let id = accounts.first(where: { $0.value.browserProfileID == profile && $0.value.webStatus == previously })?.key
        else { return false }
        accounts[id]?.browserStatus = .unknown
        return true
    }

    mutating func recordBillingPeriod(_ period: BillingPeriod, profile: UUID, email: String, now: Date = .now) -> Bool {
        let matches = accounts.filter { $0.value.browserProfileID == profile }
        guard matches.count == 1, let (id, account) = matches.first,
              account.webStatus == .signedIn, account.browserAppearance?.mismatched != true,
              let address = AccountIdentity.normalizedEmail(email), address.contains("@"), AccountIdentity.normalizedEmail(account.email) == address,
              period.plan == account.personalPlan, period.day.source == .billing,
              period.day.date >= Calendar.current.startOfDay(for: now),
              period.day.date <= now.addingTimeInterval(2 * 366 * 86400),
              (account.billingCheckedAt ?? .distantPast) <= now else { return false }
        accounts[id]?.billingPeriod = period
        accounts[id]?.billingCheckedAt = now
        return true
    }

    mutating func recordCheckedWebIdentity(email: String, profile: UUID) -> Bool {
        guard let address = AccountIdentity.normalizedEmail(email), address.contains("@"),
              let id = accounts.first(where: { $0.value.browserProfileID == profile })?.key,
              let expected = AccountIdentity.normalizedEmail(accounts[id]?.email) else { return false }
        if expected == address {
            guard accounts[id]?.browserAppearance?.mismatched == true else { return false }
            accounts[id]?.browserAppearance = nil
        } else {
            guard accounts[id]?.browserAppearance?.mismatched != true || accounts[id]?.webStatus != .unknown else { return false }
            accounts[id]?.browserStatus = .unknown
            accounts[id]?.browserAppearance = BrowserAppearance(photo: nil, badge: nil, mismatched: true)
        }
        return true
    }

    mutating func recordBrowserAvatar(_ url: URL?, badge: WebAvatarBadge? = nil, email: String?, profile: UUID) -> Bool {
        guard url.map(CodexAccountSnapshot.isUsableAvatarURL) != false,
              let account = accounts.first(where: { $0.value.browserProfileID == profile }) else { return false }
        let existing = account.value.browserAppearance
        guard let address = AccountIdentity.normalizedEmail(email) else {
            guard email == nil, account.value.webStatus == .signedIn, existing?.mismatched != true,
                  url != nil || badge != nil else { return false }
            let appearance = BrowserAppearance(photo: url, badge: badge)
            guard existing != appearance else { return false }
            accounts[account.key]?.browserAppearance = appearance
            return true
        }
        guard address == AccountIdentity.normalizedEmail(account.value.email) else {
            guard account.value.webStatus == .signedIn, existing?.mismatched != true else { return false }
            accounts[account.key]?.browserAppearance = BrowserAppearance(photo: nil, badge: nil, mismatched: true)
            return true
        }
        if url == nil && badge == nil {
            guard existing?.mismatched == true else { return false }
            accounts[account.key]?.browserAppearance = nil
            return true
        }
        guard existing != nil || account.value.browserAvatarURL != url || (badge != nil && account.value.webAvatarBadge != badge) else { return false }
        accounts[account.key]?.browserAppearance = nil
        accounts[account.key]?.browserAvatarURL = url
        if let badge { accounts[account.key]?.webAvatarBadge = badge }
        return true
    }

    func recoverableProfileIDs(from discovered: Set<Int>) -> Set<Int> {
        discovered.subtracting(profileBindings.values).subtracting(retiredProfiles)
    }

    mutating func removeAccount(_ id: Int) {
        guard let record = accounts.removeValue(forKey: id) else { return }
        accountOrder.removeAll { $0 == id }
        pinnedAccounts.remove(id)
        if let key = record.authenticatorID { pendingAuthenticatorRemovals.insert(key) }
        retiredAccountIDs.insert(id)
        let identity = AccountIdentity(email: record.email, userID: record.userID, workspaceID: record.accountID)
        if identity.identifiesUser { removedIdentities.insert(identity.fingerprint) }
        var profiles = previousProfiles.removeValue(forKey: id) ?? []
        if let profile = profileBindings.removeValue(forKey: id) { profiles.insert(profile) }
        profiles.subtract(profileBindings.values)
        retiredProfiles.formUnion(profiles)
        pendingProfileRemovals.formUnion(profiles)
        if let profile = record.browserProfileID, !accounts.values.contains(where: { $0.browserProfileID == profile }) {
            pendingWebsiteRemovals.insert(profile)
        }
        if originalSlot == id { originalSlot = nil }
        if lastOpened == id { lastOpened = nil }
        if selection == id { selection = originalSlot ?? accounts.keys.min() }
    }

    func ignoresAutomaticLogin(_ snapshot: CodexAccountSnapshot) -> Bool {
        guard !removedIdentities.isEmpty else { return false }
        let key = AccountIdentity(email: snapshot.email, userID: snapshot.userID, workspaceID: snapshot.accountID).fingerprint
        return removedIdentities.contains { $0.matchStrength(with: key) > 0 }
    }

    fileprivate mutating func allowLogin(_ snapshot: CodexAccountSnapshot) {
        guard !removedIdentities.isEmpty else { return }
        let key = AccountIdentity(email: snapshot.email, userID: snapshot.userID, workspaceID: snapshot.accountID).fingerprint
        removedIdentities = removedIdentities.filter { $0.matchStrength(with: key) == 0 }
    }

    fileprivate var reservedProfileIDs: Set<Int> { Set(profileBindings.values).union(retiredProfiles) }

    func matchingAccount(for snapshot: CodexAccountSnapshot) -> Int? {
        guard case .matched(let id) = identityMatch(snapshot) else { return nil }
        return id
    }

    private enum IdentityMatch { case matched(Int), new, ambiguous }
    private func identityMatch(_ snapshot: CodexAccountSnapshot) -> IdentityMatch {
        let identity = AccountIdentity(email: snapshot.email, userID: snapshot.userID, workspaceID: snapshot.accountID)
        guard snapshot.signedIn, identity.identifiesUser else { return .ambiguous }
        let ranked = accounts.compactMap { id, record -> (id: Int, score: Int)? in
            let old = AccountIdentity(email: record.email, userID: record.userID, workspaceID: record.accountID)
            let score = identity.matchStrength(with: old)
            return score > 0 ? (id, score) : nil
        }
        guard let strongest = ranked.map(\.score).max() else { return .new }
        let candidates = ranked.filter { $0.score == strongest }.map(\.id)
        let knownWorkspaces = Set(candidates.compactMap { accounts[$0]?.accountID })
        let knownUsers = Set(candidates.compactMap { accounts[$0]?.userID })
        if (identity.workspaceID == nil && knownWorkspaces.count > 1) ||
            (identity.userID == nil && knownUsers.count > 1) { return .ambiguous }
        // For legacy duplicates, prefer an independently authorized record.
        let id = candidates.min { left, right in
            let a = profileBindings[left] != nil, b = profileBindings[right] != nil
            return a == b ? left < right : a
        }!
        return .matched(id)
    }

    private mutating func update(_ id: Int, with snapshot: CodexAccountSnapshot) {
        let previous = accounts[id]
        var record = AccountRecord(snapshot: snapshot)
        record.email = record.email ?? previous?.email
        record.plan = record.plan ?? previous?.plan
        record.accountID = record.accountID ?? previous?.accountID
        record.userID = record.userID ?? previous?.userID
        if record.avatarURL == nil && snapshot.avatarVerified != true { record.avatarURL = previous?.avatarURL }
        record.browserProfileID = previous?.browserProfileID
        record.authenticatorID = previous?.authenticatorID
        record.browserAvatarURL = previous?.browserAvatarURL
        record.webAvatarBadge = previous?.webAvatarBadge
        record.browserAppearance = previous?.browserAppearance
        record.browserStatus = previous?.browserStatus
        record.browserWasSignedIn = previous?.browserWasSignedIn
        record.subscriptionDate = previous?.subscriptionDate
        if let previous, let plan = record.personalPlan, plan == previous.personalPlan,
           previous.email?.lowercased() == record.email?.lowercased() {
            record.billingPeriod = previous.billingPeriod
            record.billingCheckedAt = previous.billingCheckedAt
        }
        if record.plan?.lowercased() == "free" {
            record.subscriptionActiveUntil = nil
            record.subscriptionCheckedAt = nil
            record.subscriptionIssuedAt = nil
        } else if let previous, previous.plan?.lowercased() == record.plan?.lowercased(),
                  previous.subscriptionActiveUntil != nil,
                  record.subscriptionActiveUntil == nil || previous.hasNewerSubscription(than: record) {
            // A saved copy of the same login can carry older claims than the active session.
            record.subscriptionActiveUntil = previous.subscriptionActiveUntil
            record.subscriptionCheckedAt = previous.subscriptionCheckedAt
            record.subscriptionIssuedAt = previous.subscriptionIssuedAt
        }
        if record.first == nil && record.second == nil, record.error != nil, let previous, let timestamp = previous.quotaTimestamp {
            record.first = previous.first
            record.second = previous.second
            record.quotaUpdated = timestamp
        }
        accounts[id] = record
    }

    private func newID(reserving reserved: Set<Int>) -> Int {
        var id = 1
        while accounts[id] != nil || reserved.contains(id) || retiredAccountIDs.contains(id) { id += 1 }
        return id
    }

    mutating func addAuthenticatorAccount(email: String?, userID: String?, workspaceID: String?,
                                          reserving reservedSlots: Set<Int>) {
        let id = newID(reserving: reservedSlots)
        accounts[id] = AccountRecord(email: email, signedIn: false, updated: .now, accountID: workspaceID,
                                     userID: userID, authenticatorID: UUID())
    }

    @discardableResult
    mutating func recordOriginal(_ snapshot: CodexAccountSnapshot,
                                 reservedSlots: Set<Int> = []) -> OriginalLoginResult {
        var destination: Int?
        let result: OriginalLoginResult
        if !snapshot.signedIn || ignoresAutomaticLogin(snapshot) { result = .signedOut }
        else {
            switch identityMatch(snapshot) {
            case .ambiguous: result = .unidentified
            case .matched(let id): destination = id; result = .matched(id)
            case .new:
                let id = newID(reserving: reservedSlots)
                destination = id
                result = .added(id)
            }
        }
        if let previous = originalSlot, previous != destination, isOriginalOnly(previous) {
            accounts[previous]?.signedIn = false
            accounts[previous]?.error = nil
        }
        if let destination { update(destination, with: snapshot) }
        originalSlot = destination
        return result
    }

    @discardableResult
    mutating func registerProfile(_ snapshot: CodexAccountSnapshot, profileID: Int) -> OriginalLoginResult {
        guard snapshot.signedIn, !ignoresAutomaticLogin(snapshot) else { return .signedOut }
        guard profileID > 0, !retiredProfiles.contains(profileID) else { return .unidentified }
        let destination: Int
        let result: OriginalLoginResult
        switch identityMatch(snapshot) {
        case .ambiguous: return .unidentified
        case .matched(let id): destination = id; result = .matched(id)
        case .new:
            destination = newID(reserving: [])
            result = .added(destination)
        }
        guard !profileBindings.contains(where: { $0.value == profileID && $0.key != destination }) else {
            return .unidentified
        }
        if let old = profileBindings[destination], old != profileID {
            retiredProfiles.insert(old)
            previousProfiles[destination, default: []].insert(old)
        }
        profileBindings[destination] = profileID
        update(destination, with: snapshot)
        return result
    }
}

struct WorkspaceStore {
    let directory: URL

    init(directory: URL? = nil) {
        self.directory = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("GPT20X", isDirectory: true)
    }

    private var file: URL { directory.appendingPathComponent("accounts-v2.json") }

    func load() throws -> WorkspaceState {
        let legacy = directory.appendingPathComponent("workspace-v1.json")
        for source in [file, legacy] {
            do { return try JSONDecoder().decode(WorkspaceState.self, from: Data(contentsOf: source)) }
            catch let error as CocoaError where error.code == .fileReadNoSuchFile { continue }
        }
        return WorkspaceState()
    }

    func save(_ state: WorkspaceState) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                               attributes: [.posixPermissions: 0o700])
        // Set permissions before the rename, so failure cannot be reported after
        // the new metadata was already committed to disk.
        let temporary = directory.appendingPathComponent(".workspace-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: temporary) }
        let contents = try JSONEncoder().encode(state)
        guard FileManager.default.createFile(atPath: temporary.path, contents: nil,
                                               attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteNoPermission)
        }
        let handle = try FileHandle(forWritingTo: temporary)
        do { try handle.write(contentsOf: contents); try handle.synchronize(); try handle.close() }
        catch { try? handle.close(); throw error }
        guard rename(temporary.path, file.path) == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
    }

    /// Reuse only a profile whose live identity and authorization the caller just verified.
    /// The published state is changed after both the directory and metadata have committed.
    @discardableResult
    func register(_ pending: PendingCodexProfile, in state: inout WorkspaceState,
                  reusingProfile verified: Int? = nil, select: Bool = true,
                  browserProfile: UUID? = nil, websiteSignedIn: Bool = false) throws -> OriginalLoginResult {
        try pending.validate()
        let snapshot = pending.snapshot
        let knownID = state.matchingAccount(for: snapshot)
        let existing = knownID.flatMap { state.profileID(for: $0) }
        let reuse = verified.flatMap { $0 == existing ? $0 : nil }
        let profileID = try reuse ?? pending.commit(reserving: state.reservedProfileIDs)
        var next = state
        if select { next.allowLogin(snapshot) }
        let result = next.registerProfile(snapshot, profileID: profileID)
        switch result {
        case .added(let id), .matched(let id):
            if select || next.selection == nil { next.selection = id }
            if let browserProfile, let record = next.accounts[id] {
                let replaceLoggedOut = websiteSignedIn && record.webStatus.needsAttention
                if record.browserProfileID == nil || replaceLoggedOut {
                    _ = next.bindBrowserProfile(browserProfile, to: id)
                }
                if websiteSignedIn, next.accounts[id]?.browserProfileID == browserProfile {
                    _ = next.recordWebStatus(.signedIn, profile: browserProfile)
                }
            }
            do { try save(next) } catch {
                if reuse == nil { pending.rollBackCommit(profileID) }
                throw error
            }
            state = next
        case .signedOut, .unidentified:
            if reuse == nil { pending.rollBackCommit(profileID) }
        }
        pending.discard()
        return result
    }
}
