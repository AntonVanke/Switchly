import Foundation

@main enum AccountUsageChecks {
    static func main() async throws {
        if CommandLine.arguments.dropFirst().first == "app-server" {
            try runFixture()
            return
        }
        let samples: [(Int64?, String)] = [
            (nil, "-"), (0, "0"), (999, "999"), (9_999, 9_999.formatted()), (10_000, "1 万"),
            (10_050, "1.01 万"), (1_475_222, "147.52 万"), (83_638_612, 8363.86.formatted() + " 万"),
            (99_999_999, "1 亿"), (1_569_685_951, "15.7 亿"),
            (3_836_081_777, "38.36 亿"), (999_999_999_999, "1 万亿"), (1_000_000_000_000, "1 万亿")
        ]
        for (count, label) in samples {
            precondition(tokenCount(count) == label)
        }
        let alice = UsageIdentity(userID: "u1", accountID: "w", email: "A@example.invalid")
        let bob = UsageIdentity(userID: "u2", accountID: "w", email: "B@example.invalid")
        let now = Date()
        func account(_ identity: UsageIdentity, _ total: Any, _ days: Any, age: Double = 0) throws -> AccountUsage {
            let payload: [String: Any] = ["summary": ["lifetimeTokens": total, "peakDailyTokens": 8,
                "longestRunningTurnSec": 120, "currentStreakDays": 1, "longestStreakDays": 1],
                "dailyUsageBuckets": days]
            return try AccountUsage(identity: identity, payload: JSONSerialization.data(withJSONObject: payload),
                                    fetchedAt: now.addingTimeInterval(-age))
        }
        func bucket(_ day: String, _ tokens: Int64) -> [String: Any] { ["startDate": day, "tokens": tokens] }
        let first = try account(alice, 20, [bucket("2024-02-28", 8), bucket("2024-03-01", 5)])
        let second = try account(bob, 35, [bucket("2024-02-29", 7), bucket("2024-03-01", 6)])
        let old = try account(UsageIdentity(userID: "u1", accountID: "other", email: nil), 19, [], age: 10)
        let alias = try account(UsageIdentity(userID: nil, accountID: nil, email: "a@example.invalid"), 19, [], age: 10)
        let all = UsageAggregate(profiles: [first, second, old, alias], today: "2024-03-02")
        precondition(all.profileCount == 2 && all.lifetimeTokens == 55 && all.longestRunningTurnSec == 120)
        precondition(all.daily?["2024-03-01"] == 11 && all.peakDailyTokens == 11)
        precondition(all.reportedToday == nil && all.todayReportingProfiles == 0)
        let partialToday = UsageAggregate(profiles: [first, second, old, alias], today: "2024-02-29")
        precondition(partialToday.todayReportingProfiles == 1 && partialToday.reportedToday == 7)
        precondition(all.longestStreakDays == 3 && all.currentStreakDays == 3)
        precondition(UsageAggregate(profiles: [first, second], today: "2024-03-03").currentStreakDays == 0)
        precondition(UsageAggregate(profiles: [first], today: "2024-03-03").currentStreakDays == 1)
        let missing = try account(bob, NSNull(), NSNull())
        let incomplete = UsageAggregate(profiles: [first, missing], today: "2024-03-01")
        precondition(incomplete.lifetimeTokens == nil && incomplete.daily == first.daily && incomplete.peakDailyTokens == nil)
        let day = "2024-03-01"
        let zeroDay = try account(bob, 0, [bucket(day, 0)])
        let unread = UsageIdentity(userID: "unread", accountID: nil, email: nil)
        let detail = UsageAggregate(accounts: [(8, alice, first), (3, old.identity, old), (4, bob, zeroDay),
                                               (7, unread, nil), (9, alias.identity, nil)], today: day)
        precondition(detail.series.map(\.id) == [3, 4, 7])
        precondition(detail.series.map { $0.daily?[day] } == [5, 0, nil])
        precondition(detail.reportedToday == 5 && detail.daily?[day] == 5)
        let distinct = UsageAnalysis(today: day, days: 30, accounts: detail.series)
        precondition(distinct.total == 13 && distinct.rankings.map(\.id) == [3, 4, 7])
        let mismatched = UsageAggregate(accounts: [(7, unread, first)], today: day)
        precondition(mismatched.series.count == 1 && mismatched.series[0].daily == nil && mismatched.daily == nil)
        let zero = try account(bob, 0, [])
        let knownZero = UsageAggregate(profiles: [zero], today: "2024-02-29")
        precondition(knownZero.lifetimeTokens == 0 && knownZero.daily?.isEmpty == true)
        precondition(UsageAggregate(profiles: [], today: "2024-03-01").daily == nil)
        let malformed = try account(bob, true, [bucket("2023-02-29", 4)])
        precondition(malformed.lifetimeTokens == nil && malformed.daily == nil)
        let duplicate = try account(bob, 10, [bucket("2024-02-28", 7), bucket("2024-02-28", 7)])
        precondition(duplicate.daily?["2024-02-28"] == 7)
        let conflict = try account(bob, 10, [bucket("2024-02-28", 7), bucket("2024-02-28", 2)])
        precondition(conflict.daily == nil)
        let tooLarge = try account(bob, Int64.max, [bucket("2024-02-28", .max)])
        let overflow = UsageAggregate(profiles: [first, tooLarge], today: "2024-03-01")
        precondition(overflow.lifetimeTokens == nil && overflow.daily == nil)
        let cache = try JSONDecoder().decode(AccountUsage.self, from: JSONEncoder().encode(first))
        precondition(cache == first)
        checkAnalysis()
        try await checkRPC(expected: alice)
        print("Usage checks passed: RPC identity, duplicate workspaces, reporting gaps, trends, period comparisons and account shares.")
    }

    private static func checkAnalysis() {
        let week = UsageAnalysis(today: "2024-03-02", days: 7, accounts: [
            .init(id: 1, daily: nil),
            .init(id: 2, daily: ["2024-02-19": 0, "2024-02-26": 0]),
            .init(id: 3, daily: ["2024-02-18": 10, "2024-02-21": 10, "2024-02-22": 20,
                                 "2024-02-25": 10, "2024-02-29": 10]),
            .init(id: 4, daily: ["2024-02-18": 10, "2024-02-19": 10, "2024-02-23": 100, "2024-02-24": 5,
                                 "2024-02-25": 20, "2024-02-26": 0, "2024-02-28": 3, "2024-03-02": 100,
                                 "2024-03-03": 999])
        ])
        precondition(week.points.map(\.total) == [30, 0, nil, 3, 10, nil, 100])
        precondition(week.weekdayAverages == [0, nil, 3, 10, nil, 100, 30])
        precondition(week.points.map(\.reportingCount) == [2, 2, 0, 1, 1, 0, 1])
        precondition(week.points[4].key == "2024-02-29" && week.peak?.key == "2024-03-02")
        precondition(week.total == 143 && week.activeDays == 4 && week.reportedDays == 5)
        precondition(week.isPartial && week.average == 29 && week.comparableDays == 3 && week.change == -0.2)
        precondition(week.rankings.map(\.id) == [4, 3, 2, 1])
        precondition(week.rankings.map(\.total) == [123, 20, 0, nil])
        precondition(week.rankings.map(\.activeDays) == [3, 2, 0, 0])
        precondition(week.rankings.map(\.reportedDays) == [4, 2, 1, 0])
        precondition(week.rankings.map(\.share) == [123.0 / 143, 20.0 / 143, 0, nil])
        precondition(week.rankings.map(\.change) == [0, -1.0 / 3, nil, nil])

        let end = UsageDay.date("2025-01-01")!
        let days = Dictionary(uniqueKeysWithValues: (0..<180).map { offset in
            (UsageDay.key(end.addingTimeInterval(-Double(offset) * 86_400), timeZone: .gmt), Int64(offset < 90 ? 2 : 1))
        })
        let quarter = UsageAnalysis(today: "2025-01-01", days: 90, accounts: [.init(id: 1, daily: days)])
        precondition(quarter.points.first?.key == "2024-10-04" && quarter.points.last?.key == "2025-01-01")
        precondition(!quarter.isPartial && quarter.change == 1 && quarter.comparableDays == 89)
        precondition(quarter.weekdayAverages == Array(repeating: 2, count: 7))
        let sparse = UsageAnalysis(today: "2025-01-01", days: 30, accounts: [
            .init(id: 1, daily: ["2024-12-11": 7, "2024-12-25": 0, "2025-01-01": 1])
        ])
        precondition(sparse.weekdayAverages == [nil, nil, 3, nil, nil, nil, nil])
        let empty = UsageAnalysis(today: "2025-01-01", days: 30, accounts: [])
        precondition(empty.points.count == 30 && empty.total == nil && empty.average == nil && empty.peak == nil)
        let zero = UsageAnalysis(today: "2025-01-01", days: 7, accounts: [.init(id: 1, daily: ["2025-01-01": 0])])
        precondition(zero.total == 0 && zero.average == 0 && zero.peak?.total == 0)
        precondition(zero.rankings.first?.share == nil && zero.change == nil && zero.comparableDays == 0)
        let overflow = UsageAnalysis(today: "2025-01-01", days: 7, accounts: [
            .init(id: 1, daily: ["2025-01-01": .max, "2024-12-31": 1]),
            .init(id: 2, daily: ["2025-01-01": 1])
        ])
        precondition(overflow.total == nil && overflow.points.last?.total == nil && overflow.average == nil)
        precondition(overflow.peak == nil && overflow.rankings.allSatisfy { $0.share == nil })
    }

    private static func checkRPC(expected: UsageIdentity) async throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: temp) }
        let service = CodexAccounts(baseDirectory: temp, executable: URL(fileURLWithPath: CommandLine.arguments[0]))
        let directory = try service.home(for: 1)
        let value = try await service.readUsage(home: directory, expected: expected)
        precondition(value.identity == expected && value.lifetimeTokens == 99)
        let trace = directory.appendingPathComponent("usage-requested")
        precondition(FileManager.default.fileExists(atPath: trace.path))
        try FileManager.default.removeItem(at: trace)
        let wrong = UsageIdentity(userID: "u2", accountID: "w", email: expected.email)
        do {
            _ = try await service.readUsage(home: directory, expected: wrong)
            preconditionFailure("Read a different user's statistics")
        } catch CodexAccountError.invalidReply {}
        precondition(!FileManager.default.fileExists(atPath: trace.path))
        try Data().write(to: directory.appendingPathComponent("switch-during-read"))
        do {
            _ = try await service.readUsage(home: directory, expected: expected)
            preconditionFailure("Accepted a response during account switch")
        } catch CodexAccountError.invalidReply {}
        precondition(FileManager.default.fileExists(atPath: trace.path))
    }

    private static func runFixture() throws {
        let path = ProcessInfo.processInfo.environment["CODEX_HOME"]!
        let directory = URL(fileURLWithPath: path)
        var sawUsage = false
        while let line = readLine() {
            let request = try JSONSerialization.jsonObject(with: Data(line.utf8)) as! [String: Any]
            guard let id = request["id"] as? Int else { continue }
            var result: [String: Any]
            switch request["method"] as? String {
            case "initialize": result = ["codexHome": path]
            case "account/read":
                let changed = sawUsage && FileManager.default.fileExists(atPath: directory.appendingPathComponent("switch-during-read").path)
                result = ["account": ["type": "chatgpt", "email": "a@example.invalid"], "userId": changed ? "u2" : "u1",
                          "workspaceRouting": ["chatgptAccountId": "w"]]
            case "account/usage/read":
                let parameters = request["params"] as? [String: Any]
                precondition(parameters?.isEmpty == true)
                try Data().write(to: directory.appendingPathComponent("usage-requested"))
                sawUsage = true
                result = ["summary": ["lifetimeTokens": 99]]
            default: preconditionFailure("unexpected RPC")
            }
            var data = try JSONSerialization.data(withJSONObject: ["id": id, "result": result])
            data.append(10)
            try FileHandle.standardOutput.write(contentsOf: data)
        }
    }
}
