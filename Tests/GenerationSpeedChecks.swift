import Foundation
import SQLite3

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
        try await outputChecks(home:home,file:file,now:now,date:date,calendar:calendar)
        try streamChecks()
        try logChecks(home:home,now:now)
        try await coldChecks(home:home,file:file,now:now,date:date,calendar:calendar)
        print("Generation speed, provenance, weighting, gaps, cache and rotation passed")
    }
    static func outputChecks(home:URL,file:URL,now:Int64,date:Date,calendar:Calendar) async throws {
        func stamp(_ ms:Int64) -> String {
            Date(timeIntervalSince1970:Double(ms)/1000).ISO8601Format(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
        }
        func usage(_ id:String, _ end:Int64, _ count:Int, turn:String = "t") -> String {
            #"{"timestamp":"\#(stamp(end))","type":"token_usage_record","payload":{"model":"gpt-m","response_id":"\#(id)","turn_id":"\#(turn)","usage":{"output_tokens":\#(count),"reasoning_output_tokens":20,"input_tokens":95500},"turn_token_usage":{"output_tokens":55555}}}"# + "\n"
        }
        func tool(_ end:Int64) -> String {
            #"{"timestamp":"\#(stamp(end))","type":"response_item","payload":{"type":"custom_tool_call","input":"private-fixture-body"}}"# + "\n"
        }
        var input = context("gpt-m")
        input += sample("a",now-59_000,1000,0,kind:"Reasoning") + tool(now-58_000) + usage("older",now-57_300,160)
        input += sample("wait",now-4_000,53_000,0,kind:"CommandExecution")
        input += sample("b",now-3_200,800,0,kind:"Reasoning") + tool(now-3_000) + usage("code",now-2_990,40)
        input += usage("code",now-2_980,40)
        input += sample("c",now-1_500,500,0,kind:"Reasoning") + sample("reply",now,1500,60) + usage("text",now+9,80)
        try input.write(to:file,atomically:true,encoding:.utf8)
        let meter = GenerationSpeedMeter(home:home,calendar:calendar)
        let result = await meter.read(now:date.addingTimeInterval(0.2))
        guard let output = result.generated?.first else { preconditionFailure("Missing generation samples during tool calls") }
        precondition(output.day.tokens == 280 && output.day.milliseconds == 5000 && output.day.segments == 3)
        precondition(output.latest == 40 && output.sampleCount == 2, "exclude delays and unrelated older samples")
        precondition(result.models[0].day.tokens == 60 && result.models[0].day.milliseconds == 1500)
        precondition(result.latestRate(now:date.addingTimeInterval(15)) == nil, "no stale menu speed")
        let writer = try FileHandle(forWritingTo:file)
        try writer.seekToEnd()
        let invalid = sample("d",now+1500,500,0,kind:"Reasoning") + tool(now+2000) + usage("mixed",now+2050,800,turn:"other")
        try writer.write(contentsOf:Data(invalid.utf8))
        let next = sample("e",now+3500,500,0,kind:"Reasoning") + tool(now+4000) + usage("new",now+4050,80)
        try writer.write(contentsOf:Data(next.dropLast(10).utf8))
        let unfinished = await meter.read(now:date.addingTimeInterval(5))
        precondition(unfinished.generated == result.generated)
        try writer.write(contentsOf:Data(next.suffix(10).utf8))
        try writer.close()
        let update = await meter.read(now:date.addingTimeInterval(5.4))
        precondition(update.generated?.first?.day.tokens == 360)
        precondition(update.latestRate(now:date.addingTimeInterval(5.4)) == 50)
        precondition(update.models == result.models)
        let more = try FileHandle(forWritingTo:file)
        try more.seekToEnd()
        let boundary = #"{"type":"event_msg","payload":{"type":"token_count"}}"# + "\n"
        let interrupted = sample("f",now+6000,700,0,kind:"Reasoning") + boundary
            + tool(now+2_640_000) + usage("after-wait", now+2_640_010, 38)
        let missing = sample("g",now+2_642_000,1000,0,kind:"Reasoning") + usage("missing",now+2_642_100,500)
        let gapped = sample("h",now+2_644_000,1000,0,kind:"Reasoning")
            + sample("i",now+2_651_000,1000,40) + usage("gap",now+2_651_100,800)
        try more.write(contentsOf:Data((interrupted+missing+gapped).utf8))
        let skipped = await meter.read(now:date.addingTimeInterval(2652))
        precondition(skipped.generated?.first?.day.tokens == 360, "discard interrupted or incomplete generation time")
        let mixed = sample("long",now+2_690_000,30_000,600) + usage("long-reply",now+2_690_100,600)
            + sample("short",now+2_691_500,1000,80) + usage("short-reply",now+2_691_600,80)
        try more.write(contentsOf:Data(mixed.utf8))
        try more.close()
        let weighted = await meter.read(now:date.addingTimeInterval(2692))
        precondition(weighted.generated?.first?.latest == 30 && weighted.generated?.first?.sampleCount == 2,
                     "the previous long response may contribute at most five more seconds")
        print("Per-response generation counters, rolling weighting, tool gaps, partial lines and reply isolation passed")
    }
    static func streamChecks() throws {
        var streams = GenerationStream()
        for n in 0...20 {
            streams.record(.delta(thread:"main",item:"m",model:"gpt-a"), at:1000+Int64(n*25))
            streams.record(.delta(thread:"second",item:"s",model:"gpt-b"), at:1000+Int64(n*20))
        }
        precondition(streams.latest(at:1400) == nil)
        let value = streams.latest(at:1500)
        precondition(value?.rate == 40 && value?.model == "gpt-a")
        precondition(streams.latest(at:4500) == nil)
        streams.record(.end(thread:"main"),at:1520)
        precondition(streams.latest(at:1520) == nil)
        for n in 0...120 {
            streams.record(.delta(thread:"second",item:"s",model:"gpt-b"),at:2000+Int64(n*50))
        }
        precondition(streams.latest(at:8000)?.rate == 20)
        streams.record(.complete(thread:"second",item:"s",tokens:142),at:8010)
        precondition(streams.latest(at:8010) == nil)
        print("Live stream startup, per-conversation isolation, changing speeds, completion and stale expiry passed")
    }

    static func logChecks(home: URL, now: Int64) throws {
        let file = home.appendingPathComponent("logs_2.sqlite")
        var db: OpaquePointer?
        precondition(sqlite3_open(file.path,&db) == SQLITE_OK)
        defer { sqlite3_close(db) }
        func sql(_ value: String) {
            precondition(sqlite3_exec(db,value,nil,nil,nil) == SQLITE_OK)
        }
        sql("CREATE TABLE logs(id INTEGER PRIMARY KEY, ts, ts_nanos, target, feedback_log_body, process_uuid)")
        func event(_ offset: Int64, _ item: String? = nil, _ pid: String = "p") {
            let t = now + offset
            let kind = item == nil ? "codex_app_server::outgoing_message" : "codex_core::stream_events_utils"
            let body = item.map { "request{turn=abc model=gpt-x}: \($0) Output item item_type=\"message\" item_id=\"msg_sample\"" }
                ?? "app-server event: item/agentMessage/delta targeted_connections=1"
            sql("INSERT INTO logs(ts,ts_nanos,target,feedback_log_body,process_uuid) VALUES(\(t/1000),\(t%1000*1000000),'\(kind)','\(body)','\(pid)')")
        }
        event(-1001,"start")
        for i in 0...50 { event(-1000+Int64(i*20)); event(-1000+Int64(i*20),nil,"other") }
        var log = GenerationSpeedEvents(home:home)
        let reading = log.read(at:now)
        precondition(reading?.model == "gpt-x" && reading?.rate == 50)
        precondition(log.read(at:now+5000) == nil)
        let report = GenerationSpeed(hourStart:0,labels:[],indexing:false,models:[])
        let live = report.overlay(reading)
        precondition(live.mostRecent?.estimating == true && live.mostRecent?.day.segments == 0)
        event(50,"start")
        for i in 1...40 { event(50+Int64(i*20)) }
        precondition(log.read(at:now+900) == nil, "overlapping desktop streams cannot be attributed to a model")
        event(950,"output_item_done")
        event(960,"output_item_done")
        precondition(log.read(at:now+1000) == nil)
        print("Desktop event timestamp window, concurrency, stale and completed stream suppression passed")
    }

    static func coldChecks(home:URL,file:URL,now:Int64,date:Date,calendar:Calendar) async throws {
        let big = String(repeating:"x",count:3<<20) + "\n" + context("latest")
            + sample("at-tail",now-500,1000,60)
        try big.write(to:file,atomically:true,encoding:.utf8)
        let cold = GenerationSpeedMeter(home:home,byteBudget:128<<10,calendar:calendar)
        var reading = await cold.read(now:date)
        precondition(reading.indexing && reading.latestRate(now:date) == 60, "newest sample takes priority on a cold index")
        for i in 1...40 where reading.indexing {
            reading = await cold.read(now:date.addingTimeInterval(Double(i)*0.25))
        }
        precondition(!reading.indexing && reading.models[0].day.tokens == 60 && reading.models[0].day.segments == 1)
        print("Large-file cold start and duplicate-free index handoff passed")
    }
}
