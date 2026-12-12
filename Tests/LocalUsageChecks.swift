import Foundation

@main enum LocalUsageChecks {
    static func main() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("gpt20x-meter-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let sessions = home.appendingPathComponent("sessions/2020/01/01")
        let archive = home.appendingPathComponent("archived_sessions")
        let china = TimeZone(identifier: "Asia/Shanghai")!
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = china
        let today = calendar.startOfDay(for: now)
        let previous = today.addingTimeInterval(-30)
        let meter = LocalUsageMeter(home: home, byteBudget: 300_000, timeZone: china)
        let empty = await meter.read(now: now)
        precondition(!empty.isAvailable && empty.tokens == 0)
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: archive, withIntermediateDirectories: true)
        let parent = sessions.appendingPathComponent("rollout-old-" + UUID().uuidString + ".jsonl")
        let child = sessions.appendingPathComponent("rollout-child-" + UUID().uuidString + ".jsonl")
        let header = #"{"type":"session_meta","payload":{"creator_account_id":"alpha"}}"# + "\n"
        let separator = "\n"
        func count(_ total: Int, _ last: Int, at date: Date, fractional: Bool = true) -> String {
            let time = date.formatted(.iso8601.year().month().day().time(includingFractionalSeconds: fractional).timeZone(separator: .colon))
            return #"{"timestamp":"\#(time)","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"total_tokens":\#(total)},"last_token_usage":{"total_tokens":\#(last)}}}}"# + separator
        }
        func touch(_ file: URL, time: Date = now) throws {
            try FileManager.default.setAttributes([.modificationDate: time], ofItemAtPath: file.path)
        }
        func append(_ line: String, to file: URL) throws {
            let h = try FileHandle(forWritingTo: file)
            defer { try? h.close() }
            try h.seekToEnd(); try h.write(contentsOf: Data(line.utf8)); try touch(file)
        }
        func finish(_ meter: LocalUsageMeter, at instant: Date) async -> LocalUsageReading {
            for _ in 0..<500 {
                let sample = await meter.read(now: instant)
                if !sample.isCatchingUp { return sample }
            }
            preconditionFailure("incremental scanner failed to finish")
        }
        let garbage = #"{"type":"response_item","payload":{"type":"message","text":""# + String(repeating: "z", count: 600_000) + #""}}"# + separator
        let current = count(1_020, 20, at: now, fractional: false)
        let latest = count(1_065, 45, at: now)
        try Data((header + count(1_000, 60, at: previous) + garbage + current + current + latest).utf8).write(to: parent)
        try touch(parent)
        // A fork's copied parent totals may have timestamps from today.
        let fork = #"{"type":"session_meta","payload":{"forked_from_id":"parent","subagent_history_start_ordinal":3}}"# + separator
        try Data((fork + count(20_001, 1, at: now) + count(20_020, 19, at: now) + count(60, 10, at: now)).utf8).write(to: child)
        try touch(child)
        let scanAt = now.addingTimeInterval(5)
        let initial = await meter.read(now: scanAt)
        precondition(initial.isAvailable && initial.isCatchingUp)
        let finished = await finish(meter, at: scanAt)
        precondition(finished.tokens == 75 && !finished.hasGaps && finished.dayStart == today)
        let incomplete = count(1_080, 15, at: now).dropLast()
        try append(String(incomplete), to: parent)
        let paused = await meter.read(now: scanAt)
        precondition(paused.tokens == 75)
        try append(separator, to: parent)
        let resumed = await meter.read(now: scanAt)
        precondition(resumed.tokens == 90)
        try FileManager.default.copyItem(at: parent, to: archive.appendingPathComponent(parent.lastPathComponent))
        try touch(archive.appendingPathComponent(parent.lastPathComponent))
        let restarted = LocalUsageMeter(home: home, byteBudget: 300_000, timeZone: china)
        let restart = await finish(restarted, at: scanAt)
        precondition(restart.tokens == 90 && !restart.hasGaps)
        try FileManager.default.removeItem(at: archive.appendingPathComponent(parent.lastPathComponent))
        try Data((header + count(100, 5, at: now)).utf8).write(to: parent, options: .atomic)
        try touch(parent)
        let replaced = await finish(meter, at: scanAt.addingTimeInterval(5))
        precondition(replaced.tokens == 15)
        let unknown = sessions.appendingPathComponent("rollout-fork-" + UUID().uuidString + ".jsonl")
        try Data((#"{"type":"session_meta","payload":{"forked_from_id":"legacy"}}"# + separator + count(200, 200, at: now)).utf8).write(to: unknown)
        try touch(unknown)
        let gap = await finish(meter, at: scanAt.addingTimeInterval(10))
        precondition(gap.tokens == 15 && gap.hasGaps)
        let nextDay = calendar.date(byAdding: .day, value: 1, to: today)!
        try append(count(135, 35, at: nextDay), to: parent)
        try touch(parent, time: nextDay)
        let rollover = await finish(meter, at: nextDay.addingTimeInterval(1))
        precondition(rollover.tokens == 35 && rollover.dayStart == nextDay && !rollover.hasGaps)
        let cache = home.appendingPathComponent("cache/local.json")
        let writer = LocalUsageMeter(home: home, byteBudget: 4096, timeZone: china, cacheURL: cache, now: scanAt)
        let persisted = await finish(writer, at: scanAt)
        precondition(persisted.tokens == 15)
        let storedBytes = try Data(contentsOf: cache)
        precondition(!String(decoding: storedBytes, as: UTF8.self).contains("creator_account_id"))
        let large = Data((header + garbage + count(10, 10, at: now)).utf8)
        try large.write(to: parent, options: .atomic)
        try touch(parent)
        let rebuilding = LocalUsageMeter(home: home, byteBudget: 4096, timeZone: china, cacheURL: cache, now: scanAt)
        precondition(rebuilding.cachedReading?.tokens == 15)
        let firstFrame = await rebuilding.read(now: scanAt)
        precondition(firstFrame.tokens == 15 && firstFrame.isCatchingUp)
        let partialFile = home.appendingPathComponent("cache/partial.json")
        let early = LocalUsageMeter(home: home, byteBudget: 4096, timeZone: china, cacheURL: partialFile, now: scanAt)
        let firstChunk = await early.read(now: scanAt)
        precondition(firstChunk.isCatchingUp)
        let reopenedEarly = LocalUsageMeter(home: home, byteBudget: 4096, timeZone: china, cacheURL: partialFile, now: scanAt)
        precondition(reopenedEarly.cachedReading == firstChunk)
        let corrected = await finish(rebuilding, at: scanAt)
        precondition(corrected.tokens == 20)
        let partialTail = count(22, 12, at: now)
        try append(String(partialTail.dropLast()), to: parent)
        _ = await rebuilding.read(now: scanAt)
        try append(separator, to: parent)
        let warm = LocalUsageMeter(home: home, byteBudget: 4096, timeZone: china, cacheURL: cache, now: scanAt)
        precondition(warm.cachedReading?.tokens == 20)
        let incremental = await warm.read(now: scanAt)
        precondition(!incremental.isCatchingUp && incremental.tokens == 32)
        let again = await warm.read(now: scanAt)
        precondition(again.tokens == 32)
        let next = LocalUsageMeter(home: home, timeZone: china, cacheURL: cache, now: nextDay)
        let other = LocalUsageMeter(home: archive, timeZone: china, cacheURL: cache, now: scanAt)
        precondition(next.cachedReading == nil && other.cachedReading == nil)
        try Data("broken".utf8).write(to: cache, options: .atomic)
        let broken = LocalUsageMeter(home: home, byteBudget: 4096, timeZone: china, cacheURL: cache, now: scanAt)
        precondition(broken.cachedReading == nil)
        let repaired = await finish(broken, at: scanAt)
        precondition(repaired.tokens == 32)
        print("Local usage checks passed: local midnight, real count deltas, forks and archives, partial lines, rotation, cached first frame, resumable checkpoints and day/source isolation.")
    }
}
