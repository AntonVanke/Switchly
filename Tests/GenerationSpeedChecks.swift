import Foundation

@main enum GenerationSpeedChecks {
    private static func context(_ model: String, turn: String = "t") -> String {
        #"{"type":"turn_context","payload":{"turn_id":"\#(turn)","model":"\#(model)"}}"# + "\n"
    }

    private static func sample(_ id: String, _ end: Int64, _ ms: Int64, _ tokens: Int64,
                               turn: String = "t", kind: String = "AgentMessage", reported: String? = nil) -> String {
        let identifier = reported.map { #","response_model":"\#($0)""# } ?? ""
        return #"{"type":"event_msg","payload":{"type":"item_completed","turn_id":"\#(turn)","item":{"id":"\#(id)","type":"\#(kind)","content":[{"text":"private-fixture-body"}]},"started_at_ms":\#(end-ms),"completed_at_ms":\#(end),"content_token_count":\#(tokens)\#(identifier)}}"# + "\n"
    }

    static func main() async throws {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: home) }
        let folder = home.appendingPathComponent("sessions/2020/03/01")
        let archived = home.appendingPathComponent("archived_sessions")
        for directory in [folder, archived] {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        let file = folder.appendingPathComponent("rollout-active.jsonl")
        let cache = home.appendingPathComponent("cache.json")
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let boundary = Int64(calendar.dateInterval(of: .hour, for: .now)!.start.timeIntervalSince1970) * 1000
        let now = boundary + 3_600_000 - 100_000
        let date = Date(timeIntervalSince1970: Double(now)/1000)
        let meter = GenerationSpeedMeter(home: home, cache: cache, byteBudget: 680, calendar: calendar)
        var raw = context("gpt-m")
        for i in 0..<5 {
            raw += sample("past-\(i)", now - 86_400_000*2 - Int64(i*3000), 2000, 100)
        }
        raw += sample("old", now - 10*86_400_000, 1000, 700)
        raw += sample("tiny", now - 1, 3, 65) + sample("zero", now - 2, 0, 1)
        raw += sample("tool", now - 100, 2000, 100, kind: "CommandExecution")
        raw += sample("user", now - 100, 2000, 100, kind: "UserMessage")
        raw += sample("cross", boundary + 750, 1000, 80)
        let repeated = sample("one", now - 60_000, 1000, 10)
        raw += repeated + repeated
        raw += sample("two", now - 30_000, 3000, 60)
        raw += sample("three", now, 1000, 30)
        try raw.write(to: file, atomically: true, encoding: .utf8)
        let fork = archived.appendingPathComponent("rollout-fork.jsonl")
        try (context("gpt-m") + repeated).write(to: fork, atomically: true, encoding: .utf8)
        let symlink = folder.appendingPathComponent("rollout-link.jsonl")
        let elsewhere = home.appendingPathComponent("external.jsonl")
        try (context("external") + sample("external", now, 2000, 100)).write(to: elsewhere, atomically: true, encoding: .utf8)
        try fm.createSymbolicLink(at: symlink, withDestinationURL: elsewhere)
        var report = await meter.read(now: date)
        precondition(report.indexing)
        var tick = 0
        while report.indexing && tick < 100 {
            tick += 1
            report = await meter.read(now: date.addingTimeInterval(Double(tick)))
        }
        precondition(!report.indexing && report.models.count == 1 && report.labels.count == 24)
        let m = report.models[0]
        precondition(m.id == "gpt-m" && m.source == .selected && m.latest == 30)
        precondition(m.day.rate == 30 && m.day.tokens == 180 && m.day.milliseconds == 6000)
        precondition(m.hours[22].tokens == 20 && m.hours[22].milliseconds == 250)
        precondition(m.hours[23].tokens == 160 && m.hours[23].milliseconds == 5750)
        precondition(m.hours[21].rate == nil && m.history.segments == 5 && m.baseline == 50)
        precondition(m.recent.rate == 20 && m.slower)
        let cached = try String(contentsOf: cache, encoding: .utf8)
        precondition(!cached.contains("private-fixture-body") && !cached.contains(file.path))
        let warmed = GenerationSpeedMeter(home: home, cache: cache, calendar: calendar)
        let quick = await warmed.read(now: date.addingTimeInterval(30))
        precondition(quick.models == report.models)
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        let new = sample("reported", now + 40_000, 1000, 52, reported: "gpt-report")
        try handle.write(contentsOf: Data(new.prefix(40).utf8))
        let unfinished = await warmed.read(now: date.addingTimeInterval(42))
        precondition(unfinished.models == report.models)
        var tail = String(new.dropFirst(40))
        tail += #"{"type":"event_msg","payload":{"type":"model_rerouted","turn_id":"t","to_model":"gpt-route"}}"# + "\n"
        tail += sample("routed", now + 44_000, 1000, 50)
        tail += sample("mismatch", now + 46_000, 1000, 60, turn: "other")
        tail += context("next", turn: "b") + sample("new", now + 48_000, 1000, 60, turn: "b")
        try handle.write(contentsOf: Data(tail.utf8))
        try handle.close()
        let changed = await warmed.read(now: date.addingTimeInterval(50))
        precondition(changed.models.map(\.id) == ["next", "unknown", "gpt-route", "gpt-report", "gpt-m"])
        precondition(changed.models.map(\.source) == [.selected, .unknown, .rerouted, .reported, .selected])
        precondition(changed.models[0].baseline == nil && !changed.models[0].slower)
        let sampleTime = date.addingTimeInterval(50)
        precondition(changed.latestRate(now: sampleTime) == 60)
        precondition(changed.models[0].pulseStamp(at: sampleTime) == changed.models[0].lastAt)
        precondition(changed.models[0].pulseStamp(at: sampleTime.addingTimeInterval(12)) == nil)
        precondition(changed.latestRate(now: sampleTime.addingTimeInterval(75)) == nil)
        let stale = await warmed.read(now: date.addingTimeInterval(1000))
        precondition(stale.models.allSatisfy { !$0.slower && $0.recent.rate == nil })
        try fm.removeItem(at: file)
        try fm.removeItem(at: fork)
        let empty = await warmed.read(now: date.addingTimeInterval(1010))
        precondition(empty.models.isEmpty)
        print("Generation speed, provenance, weighting, gaps, cache and rotation passed")
    }
}
