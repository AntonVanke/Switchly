import Foundation

@main enum AccountUsageChecks {
    static func main() async throws {
        if CommandLine.arguments.dropFirst().first == "app-server" {
            try runFixture()
            return
        }
        let samples: [(Int64?, String)] = [
            (nil, "-"), (0, "0"), (999, "999"), (10_000, "1 万"),
            (99_999_999, "1 亿"), (1_569_685_951, "15.7 亿"),
            (3_836_081_777, "38.36 亿"), (1_000_000_000_000, "1 万亿")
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
        try await checkRPC(expected: alice)
        print("Usage checks passed: profile identity around RPC, nullable metrics, duplicate workspaces, daily union, leap day and partial coverage.")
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
