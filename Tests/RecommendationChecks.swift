import Foundation

@main enum RecommendationChecks {
    static func main() throws {
        let now = Date(timeIntervalSince1970: 10_000)
        func instant(_ offset: Int) -> Date { now.addingTimeInterval(TimeInterval(offset)) }
        func window(_ remaining: Int, reset: Int? = nil) -> QuotaRecord {
            QuotaRecord(remaining: remaining, resetsAt: reset.map(instant))
        }
        func account(_ first: QuotaRecord?, _ second: QuotaRecord? = nil) -> AccountRecord {
            AccountRecord(signedIn: true, first: first, second: second, updated: now)
        }
        func choose(_ accounts: [AccountRecord], at instant: Date? = nil, authorized: Set<Int>? = nil) -> AccountRecommendation? {
            let numbered = Dictionary(uniqueKeysWithValues: accounts.enumerated().map { ($0.offset + 1, $0.element) })
            return AccountRecommendation.choose(currentID: 1, accounts: numbered, authorized: authorized ?? Set(numbered.keys), at: instant ?? now)
        }
        let blocked = account(window(0, reset: 800))
        let low = account(window(95), window(3))
        let usable = account(window(44), window(52))
        var free = account(window(100))
        free.plan = " Free "
        var pro = usable
        pro.plan = "Pro"
        func automatic(_ record: AccountRecord, authorized: Set<Int> = [2, 3]) -> Int? {
            AccountRecommendation.automatic(currentID: 1, accounts: [1:blocked, 2:free, 3:record],
                                             authorized: authorized, at: now)?.accountID
        }
        precondition(automatic(pro) == 3 && automatic(free) == nil && automatic(usable) == nil)
        precondition(automatic(pro, authorized: [2]) == nil)
        pro.quotaUpdated = instant(-301)
        precondition(automatic(pro) == nil)
        precondition(choose([blocked, free])?.accountID == 2)
        var state = WorkspaceState(accounts: [1:blocked, 2:free, 3:usable, 4:low], selection: 3)
        state.moveAccount(4, to: 2)
        precondition(state.orderedAccounts == [1, 4, 2, 3])
        state.setPinned(true, id: 3)
        state.setPinned(true, id: 2)
        state.moveAccount(3, to: 2)
        state.moveAccount(1, to: 3)
        let reloaded = try JSONDecoder().decode(WorkspaceState.self, from: JSONEncoder().encode(state))
        precondition(reloaded.orderedAccounts == [3, 2, 1, 4] && reloaded.selection == 3)
        state.removeAccount(3)
        state.accounts[5] = usable
        precondition(state.orderedAccounts == [2, 1, 4, 5] && state.pinnedAccounts == [2])
        precondition(choose([blocked, low, usable]) == AccountRecommendation(accountID: 3, reason: .remaining(44)))
        precondition(choose([usable, blocked]) == nil)
        precondition(choose([blocked, low, usable], authorized: [2])?.accountID == 2)
        var stale = usable
        stale.updated = instant(-301)
        precondition(choose([blocked, stale]) == nil)
        precondition(choose([blocked, stale, low])?.accountID == 3)
        var failed = usable
        failed.error = "unavailable"
        precondition(choose([blocked, failed]) == nil)
        var signedOut = usable
        signedOut.signedIn = false
        precondition(choose([blocked, signedOut])?.reason == .scheduled(instant(800)))
        var allowed = account(nil)
        allowed.allowed = true
        precondition(choose([blocked, allowed])?.reason == .remaining(nil))
        let blockedTwice = account(window(0, reset: 30), window(0, reset: 900))
        precondition(choose([blocked, blockedTwice])?.accountID == 1)
        precondition(choose([blockedTwice])?.reason == .scheduled(instant(900)))
        precondition(choose([account(window(0), window(0, reset: 60))]) == nil)
        precondition(choose([blockedTwice, usable], at: instant(30)) == nil)
        precondition(choose([blocked, blocked, blocked])?.accountID == 1)
        func detail(_ id: String, _ expires: Int, status: String = "available", type: String = "codexRateLimits") -> [String: Any] {
            ["id": id, "expiresAt": 10_000 + expires, "status": status, "resetType": type]
        }
        // Counts may come alone. When details exist, ignore expired, redeemed, duplicate and unrelated cards.
        func cards(_ count: Int, _ rows: Any) -> CodexResetCredits {
            CodexResetCredits(summary: ["availableCount": count, "credits": rows])!
        }
        precondition(cards(1, NSNull()).count(at: now) == 1)
        precondition(cards(2, []).count(at: now) == 0)
        let detailed = cards(7, [detail("a", 10), detail("b", 0), detail("a", 10), detail("c", 20, status: "redeemed"),
                                 detail("d", 30, type: "unknown")])
        precondition(detailed.count(at: now) == 3 && detailed.nextExpiry(after: now) == instant(10))
        precondition(detailed.count(at: instant(10)) == 2 && detailed.nextExpiry(after: instant(10)) == nil)
        var credits = blocked
        credits.resetCredits = detailed
        var more = blocked
        more.resetCredits = cards(5, NSNull())
        precondition(choose([blocked, more, credits]) == AccountRecommendation(accountID: 3, reason: .resetCredit(count: 3, expiresAt: instant(10))))
        precondition(choose([blocked, more, credits], at: instant(10))?.accountID == 2)
        precondition(choose([credits, low])?.accountID == 2)
        credits.spendRestricted = true
        precondition(choose([credits]) == nil)
        precondition(AccountRecommendation.currentIsExhausted(credits, at: now))
        credits.allowed = true
        precondition(!AccountRecommendation.currentIsExhausted(credits, at: now))
        precondition(choose([blocked, credits])?.reason == .remaining(nil))
        credits.allowed = false
        credits.error = "temporary network failure"
        precondition(!AccountRecommendation.currentIsExhausted(credits, at: now))
        let restored = try JSONDecoder().decode(AccountRecord.self, from: JSONEncoder().encode(more))
        precondition(restored.resetCredits?.count(at: now) == 5)
        var legacy = try JSONSerialization.jsonObject(with: JSONEncoder().encode(more)) as! [String: Any]
        legacy.removeValue(forKey: "resetCredits")
        let migrated = try JSONDecoder().decode(AccountRecord.self, from: JSONSerialization.data(withJSONObject: legacy))
        precondition(migrated.resetCredits == nil)
        print("Recommendation checks passed: usable capacity, verified candidates, credit expiry, partial reads and multi-window recovery.")
    }
}
