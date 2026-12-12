import Foundation

enum QuotaRefresh {
    struct Failure {
        let count: Int
        let retryAt: Date

        init(after previous: Failure?, now: Date) {
            let delays: [TimeInterval] = [30, 60, 120, 240, 480, 900]
            count = min((previous?.count ?? 0) + 1, delays.count)
            retryAt = now.addingTimeInterval(delays[count - 1])
        }
    }

    static func nextRead(for record: AccountRecord, panelVisible: Bool, focused: Bool,
                         failure: Failure?, lastAttempt: Date?) -> Date {
        if let failure { return failure.retryAt }
        let windows = [record.first, record.second].compactMap { $0 }
        let low = windows.contains { $0.remaining <= 10 }
        let depleted = record.allowed == false || windows.contains { $0.remaining == 0 }
        let interval: TimeInterval
        if depleted {
            interval = panelVisible ? 300 : 900
        } else if low {
            interval = panelVisible && focused ? 30 : 120
        } else if panelVisible {
            interval = focused ? 60 : 180
        } else {
            interval = focused ? 300 : 900
        }
        var due = record.updated.addingTimeInterval(interval)
        // A successful post-reset reading supersedes the old reset timestamp, even when
        // the service returns the previous timestamp again.
        if let reset = windows.compactMap(\.resetsAt).filter({ $0 > record.updated }).min() {
            due = min(due, reset.addingTimeInterval(2))
        }
        if let expiry = record.resetCredits?.nextExpiry(after: record.updated) {
            due = min(due, expiry)
        }
        // Bound retries when a stale result is discarded after a concurrent login change.
        if let lastAttempt { due = max(due, lastAttempt.addingTimeInterval(15)) }
        return due
    }
}
