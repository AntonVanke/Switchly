import Foundation

func tokenCount(_ count: Int64?) -> String {
    guard let count else { return "-" }
    guard count >= 10_000 else { return count.formatted() }
    let scaled = Double(count)
    for (unit, divisor) in [("万", 1e4), ("亿", 1e8), ("万亿", 1e12)] {
        let value = (scaled / divisor * 100).rounded() / 100
        if value < 10_000 || unit == "万亿" {
            return value.formatted(.number.precision(.fractionLength(0...2))) + " " + unit
        }
    }
    return count.formatted()
}

/// The official profile uses calendar-day labels without a time zone or time of day.
enum UsageDay {
    private static var calendar: Calendar {
        var result = Calendar(identifier: .gregorian)
        result.timeZone = .gmt
        return result
    }

    static func date(_ key: String) -> Date? {
        let fields = key.split(separator: "-", omittingEmptySubsequences: false)
        guard fields.map(\.count) == [4, 2, 2],
              fields.allSatisfy({ $0.utf8.allSatisfy { (48...57).contains($0) } }),
              let year = Int(fields[0]), year > 0, let month = Int(fields[1]), let day = Int(fields[2]) else { return nil }
        let components = DateComponents(year: year, month: month, day: day)
        guard components.isValidDate(in: calendar) else { return nil }
        return calendar.date(from: components)
    }

    static func key(_ date: Date, timeZone: TimeZone = .current) -> String {
        var cal = calendar
        cal.timeZone = timeZone
        let parts = cal.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year!, parts.month!, parts.day!)
    }
}

struct UsageAccountSeries: Identifiable, Codable, Equatable, Sendable {
    let id: Int
    let daily: [String: Int64]?
}

#if !ACCOUNT_BROWSER
extension UsageIdentity {
    init(_ record: AccountRecord) {
        self.init(userID: record.userID, accountID: record.accountID, email: record.email)
    }
}

extension CodexAccounts {
    func readUsage(home: URL, expected: UsageIdentity) async throws -> AccountUsage {
        let (identity, data) = try await accountUsagePayload(home: home, expected: expected)
        return try AccountUsage(identity: identity, payload: data, fetchedAt: Date())
    }
}

struct AccountUsage: Equatable, Codable, Sendable {
    let identity: UsageIdentity
    let fetchedAt: Date
    let lifetimeTokens: Int64?
    let peakDailyTokens: Int64?
    let longestRunningTurnSec: Int64?
    let currentStreakDays: Int64?
    let longestStreakDays: Int64?
    let daily: [String: Int64]?

    init(identity: UsageIdentity, payload: Data, fetchedAt: Date) throws {
        guard let response = try JSONSerialization.jsonObject(with: payload) as? [String: Any],
              let summary = response["summary"] as? [String: Any] else { throw CodexAccountError.invalidReply }
        self.identity = identity
        self.fetchedAt = fetchedAt
        lifetimeTokens = Self.nonnegative(summary["lifetimeTokens"])
        peakDailyTokens = Self.nonnegative(summary["peakDailyTokens"])
        longestRunningTurnSec = Self.nonnegative(summary["longestRunningTurnSec"])
        currentStreakDays = Self.nonnegative(summary["currentStreakDays"])
        longestStreakDays = Self.nonnegative(summary["longestStreakDays"])
        daily = Self.buckets(response["dailyUsageBuckets"])
    }

    private static func nonnegative(_ value: Any?) -> Int64? {
        guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
              let i = Int64(exactly: n), i >= 0 else { return nil }
        return i
    }

    private static func buckets(_ value: Any?) -> [String: Int64]? {
        guard let rows = value as? [[String: Any]] else { return nil }
        var days: [String: Int64] = [:]
        for row in rows {
            guard let key = row["startDate"] as? String, UsageDay.date(key) != nil,
                  let tokens = nonnegative(row["tokens"]),
                  days[key] == nil || days[key] == tokens else { return nil }
            days[key] = tokens
        }
        return days
    }
}

struct UsageAggregate: Equatable, Sendable {
    typealias Account = (id: Int, identity: UsageIdentity, report: AccountUsage?)
    let series: [UsageAccountSeries]
    let profileCount: Int
    let todayReportingProfiles: Int
    let reportedToday: Int64?
    let lifetimeTokens: Int64?
    let peakDailyTokens: Int64?
    let longestRunningTurnSec: Int64?
    let currentStreakDays: Int64?
    let longestStreakDays: Int64?
    let daily: [String: Int64]?

    init(profiles: [AccountUsage], today: String) {
        self.init(accounts: profiles.enumerated().map { ($0.offset, $0.element.identity, $0.element) }, today: today)
    }

    init(accounts: [Account], today: String) {
        let accounts = Self.distinctAccounts(accounts)
        series = accounts.map { UsageAccountSeries(id: $0.id, daily: $0.report?.daily) }
        let unique = accounts.compactMap(\.report)
        profileCount = unique.count
        let todayValues = unique.compactMap { $0.daily?[today] }
        todayReportingProfiles = todayValues.count
        reportedToday = Self.total(todayValues.map(Optional.some))
        lifetimeTokens = Self.total(unique.map(\.lifetimeTokens))
        let durations = unique.compactMap(\.longestRunningTurnSec)
        longestRunningTurnSec = durations.count == unique.count ? durations.max() : nil
        daily = Self.combinedDays(unique)
        if unique.count == 1, let one = unique.first {
            peakDailyTokens = one.peakDailyTokens
            currentStreakDays = one.currentStreakDays
            longestStreakDays = one.longestStreakDays
        } else if let daily, unique.allSatisfy({ $0.daily != nil }) {
            peakDailyTokens = daily.values.max() ?? 0
            let streaks = Self.streaks(daily, today: today)
            currentStreakDays = streaks.current
            longestStreakDays = streaks.longest
        } else {
            peakDailyTokens = nil
            currentStreakDays = nil
            longestStreakDays = nil
        }
    }

    // profiles/me is a person's stats page. A default login, saved copy and
    // workspace alias for that person must not multiply their lifetime tokens.
    private static func distinctAccounts(_ inputs: [Account]) -> [Account] {
        let accounts: [Account] = inputs.map { input in
            if let report = input.report, input.identity.matches(report.identity) {
                return (input.id, report.identity, report)
            }
            return (input.id, input.identity, nil)
        }
        var usersByEmail: [String: Set<String>] = [:]
        for identity in accounts.map(\.identity) {
            if let user = identity.userID, let email = identity.email {
                usersByEmail[email, default: []].insert(user)
            }
        }
        var representatives: [String: Account] = [:]
        for var account in accounts.sorted(by: { $0.id < $1.id }) {
            let identity = account.identity
            var key = "slot/\(account.id)"
            if let user = identity.userID {
                key = "user/" + user
            } else if let email = identity.email {
                let users = usersByEmail[email] ?? []
                if users.count <= 1 { key = users.first.map { "user/" + $0 } ?? "email/" + email }
                else { account.report = nil }
            }
            if var prior = representatives[key] {
                if let report = account.report, report.fetchedAt > (prior.report?.fetchedAt ?? .distantPast) {
                    prior.report = report
                    representatives[key] = prior
                }
            } else { representatives[key] = account }
        }
        return representatives.values.sorted { $0.id < $1.id }
    }

    private static func total(_ values: [Int64?]) -> Int64? {
        guard !values.isEmpty else { return nil }
        var total: Int64 = 0
        for value in values {
            guard let value else { return nil }
            let (sum, overflow) = total.addingReportingOverflow(value)
            guard !overflow else { return nil }
            total = sum
        }
        return total
    }

    private static func combinedDays(_ records: [AccountUsage]) -> [String: Int64]? {
        let maps = records.compactMap(\.daily)
        guard !maps.isEmpty else { return nil }
        var result: [String: Int64] = [:]
        for daily in maps {
            for (day, tokens) in daily {
                let (sum, overflow) = result[day, default: 0].addingReportingOverflow(tokens)
                guard !overflow else { return nil }
                result[day] = sum
            }
        }
        return result
    }

    private static func streaks(_ daily: [String: Int64], today: String) -> (current: Int64?, longest: Int64) {
        // UTC is only a stable arithmetic calendar for the service's date-only labels.
        let activeDays = daily.filter { $0.value > 0 }.keys.compactMap(UsageDay.date).sorted()
        var previous: Date?
        var run: Int64 = 0, longest: Int64 = 0
        for date in activeDays {
            run = previous?.addingTimeInterval(86_400) == date ? run + 1 : 1
            longest = max(longest, run)
            previous = date
        }
        guard let todayDate = UsageDay.date(today) else { return (nil, longest) }
        guard let previous else { return (0, longest) }
        let gap = todayDate.timeIntervalSince(previous)
        guard gap >= 0 else { return (nil, longest) }
        return (gap <= 86_400 ? run : 0, longest)
    }
}
#endif
