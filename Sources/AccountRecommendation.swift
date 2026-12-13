import Foundation

struct AccountRecommendation: Equatable {
    enum Reason: Equatable {
        case remaining(Int?)
        case resetCredit(count: Int, expiresAt: Date?)
        case scheduled(Date)
    }

    let accountID: Int
    let reason: Reason

    enum Availability {
        case usable(Int?), exhausted, unknown
    }

    static func currentIsExhausted(_ record: AccountRecord?, at now: Date) -> Bool {
        guard let record, case .exhausted = availability(of: record, at: now) else { return false }
        return true
    }

    static func automaticRemaining(_ record: AccountRecord, at now: Date) -> Int? {
        guard let plan = record.plan?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              let observed = record.quotaTimestamp, (0...300).contains(now.timeIntervalSince(observed)),
              case .usable(let available) = availability(of: record, at: now),
              let available, available > 0 else { return nil }
        switch plan {
        case "go", "plus", "prolite", "pro", "promax", "team", "business", "self_serve_business_prolite",
             "self_serve_business_usage_based", "edu", "education", "edu_plus", "edu_pro", "enterprise", "ent26",
             "hc", "enterprise_cbp_automation", "enterprise_cbp_usage_based", "sci", "sci_plus":
            return available
        default: return nil
        }
    }

    static func automatic(currentID: Int, accounts: [Int: AccountRecord], authorized: Set<Int>, at now: Date) -> Self? {
        guard currentIsExhausted(accounts[currentID], at: now) else { return nil }
        return authorized.compactMap { id -> Self? in
            guard id != currentID, let record = accounts[id], let remaining = automaticRemaining(record, at: now) else { return nil }
            return Self(accountID: id, reason: .remaining(remaining))
        }.min { $0.precedes($1, currentID: currentID) }
    }

    static func choose(currentID: Int?, accounts: [Int: AccountRecord], authorized: Set<Int>,
                       at now: Date) -> Self? {
        guard let currentID, currentIsExhausted(accounts[currentID], at: now) else { return nil }
        var choices: [Self] = []
        var waitingForQuota = false
        for id in authorized.union([currentID]) {
            guard let record = accounts[id], record.signedIn else { continue }
            switch availability(of: record, at: now) {
            case .usable(let remaining):
                choices.append(Self(accountID: id, reason: .remaining(remaining)))
            case .unknown:
                waitingForQuota = true
            case .exhausted:
                if let recovery = recovery(for: record, at: now) {
                    choices.append(Self(accountID: id, reason: recovery))
                }
            }
        }
        let best = choices.min { $0.precedes($1, currentID: currentID) }
        if waitingForQuota, let best, case .remaining = best.reason { return best }
        return waitingForQuota ? nil : best
    }

    static func availability(of record: AccountRecord, at now: Date) -> Availability {
        let age = now.timeIntervalSince(record.updated)
        guard record.signedIn, record.error == nil, (0...300).contains(age) else { return .unknown }
        let windows = [record.first, record.second].compactMap { $0 }
        // Recheck a depleted window that crossed its boundary since the read. It
        // may still be depleted; elapsed time by itself grants no new allowance.
        if windows.contains(where: { window in
            guard window.remaining == 0, let reset = window.resetsAt else { return false }
            return reset > record.updated && reset <= now
        }) { return .unknown }
        let remaining = windows.map(\.remaining).min()
        // The account-wide decision on ordinary included usage takes precedence over
        // the bucket's spending limit, which can concern additional paid usage.
        if record.allowed == true { return .usable(remaining.flatMap { $0 > 0 ? $0 : nil }) }
        if record.allowed == false || record.spendRestricted == true || remaining == 0 { return .exhausted }
        if let remaining { return .usable(remaining) }
        return .unknown
    }

    private static func recovery(for record: AccountRecord, at now: Date) -> Reason? {
        // A quota reset does not lift a workspace spending restriction.
        guard record.spendRestricted != true else { return nil }
        if let credits = record.resetCredits, credits.count(at: now) > 0 {
            return .resetCredit(count: credits.count(at: now), expiresAt: credits.nextExpiry(after: now))
        }
        let empty = [record.first, record.second].compactMap { $0 }.filter { $0.remaining == 0 }
        let resets = empty.compactMap(\.resetsAt)
        guard resets.count == empty.count, let last = resets.max(), last > now else { return nil }
        return .scheduled(last)
    }

    private func precedes(_ other: Self, currentID: Int) -> Bool {
        switch (reason, other.reason) {
        case let (.remaining(a), .remaining(b)):
            if a != b { return (a ?? -1) > (b ?? -1) }
        case (.remaining, _): return true
        case (_, .remaining): return false
        case let (.resetCredit(ac, ae), .resetCredit(bc, be)):
            if ae != be { return (ae ?? .distantFuture) < (be ?? .distantFuture) }
            if ac != bc { return ac > bc }
        case (.resetCredit, .scheduled): return true
        case (.scheduled, .resetCredit): return false
        case let (.scheduled(a), .scheduled(b)):
            if a != b { return a < b }
        }
        if accountID == currentID { return other.accountID != currentID }
        if other.accountID == currentID { return false }
        return accountID < other.accountID
    }
}
