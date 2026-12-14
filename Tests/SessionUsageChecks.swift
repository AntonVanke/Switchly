import Foundation
import SQLite3

@main
enum SessionUsageChecks {
    private static let now = try! Date("2026-05-01T03:00:00Z", strategy: .iso8601)
    private static let zone = TimeZone(identifier: "Asia/Shanghai")!
    private static let id = "00000000-0000-4000-8000-000000000001"
    private static let header = #"{"type":"session_meta","payload":{"id":"\#(id)"}}"# + "\n"

    private static func sql(_ url: URL, _ statement: String) {
        var db: OpaquePointer?
        precondition(sqlite3_open(url.path, &db) == SQLITE_OK)
        defer { sqlite3_close(db) }
        precondition(sqlite3_exec(db, statement, nil, nil, nil) == SQLITE_OK, String(cString: sqlite3_errmsg(db)))
    }

    private static func context(_ turn: String) -> String {
        #"{"type":"turn_context","payload":{"turn_id":"\#(turn)"}}"# + "\n"
    }

    private static func usage(_ total: Int, _ input: Int? = nil, _ cached: Int? = nil, _ output: Int? = nil) -> String {
        var fields = [#""total_tokens":\#(total)"#]
        if let input { fields.append(#""input_tokens":\#(input)"#) }
        if let cached { fields.append(#""cached_input_tokens":\#(cached)"#) }
        if let output { fields.append(#""output_tokens":\#(output)"#) }
        return "{" + fields.joined(separator: ",") + "}"
    }

    private static func count(_ total: String, last: String? = nil, at time: String = "2026-05-01T01:00:00Z") -> String {
        let tail = last.map { #","last_token_usage":\#($0)"# } ?? ""
        return #"{"timestamp":"\#(time)","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":\#(total)\#(tail)}}}"# + "\n"
    }

    private static func append(_ text: String, to file: URL) throws {
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(text.utf8))
    }

    static func main() async throws {
        // SQLite's NOFOLLOW reader requires the physical path behind /var.
        let path = realpath(FileManager.default.temporaryDirectory.path, nil)!
        defer { free(path) }
        let home = URL(fileURLWithPath: String(cString: path))
            .appendingPathComponent("switchly-usage-" + UUID().uuidString)
        let sessions = home.appendingPathComponent("sessions")
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let file = sessions.appendingPathComponent("rollout-\(id).jsonl")
        let database = home.appendingPathComponent("state_5.sqlite")
        let updated = Int(now.timeIntervalSince1970)
        sql(database, """
            CREATE TABLE threads(id, rollout_path, originator, thread_source, archived, name, title, cwd, project_id, updated_at);
            CREATE TABLE projects(id, name, position);
            CREATE TABLE project_roots(project_id, path, position);
            INSERT INTO projects VALUES('project','项目 A',1);
            INSERT INTO project_roots VALUES('project','/fixture',1);
            INSERT INTO threads VALUES
             ('\(id)','\(file.path.replacingOccurrences(of: "'", with: "''"))','Codex Desktop','user',0,'  用量   汇总 ', '备用名称','/fixture/sub',NULL,\(updated)),
             ('00000000-0000-4000-8000-000000000002',NULL,'Codex Desktop','user',1,'','','',NULL,\(updated)),
             ('00000000-0000-4000-8000-000000000003',NULL,'Codex Desktop','subagent',0,'','','',NULL,\(updated)),
             ('00000000-0000-4000-8000-000000000004',NULL,'Codex Desktop','user',0,'','','',NULL,0);
            """)
        sql(home.appendingPathComponent(DesktopIndex.history), """
            CREATE TABLE thread_turns(thread_id, turn_id, first_user_item_id);
            CREATE TABLE thread_items(thread_id, item_id, item_type, item_json);
            INSERT INTO thread_turns VALUES('\(id)','today','label');
            INSERT INTO thread_items VALUES('\(id)','label','userMessage','{"content":[{"text":"  分类    明细  "}]}');
            """)
        let meter = SessionUsageMeter(home: home)
        let old = usage(100, 70, 20, 30)
        let repeated = count(usage(170, 120, 40, 50), at: "2026-04-30T15:50:00Z")
        let log = [
            header, context("old"), count(old, last: old, at: "2026-01-31T15:59:59Z"),
            context("edge"), count(usage(120, 82, 25, 38), last: usage(5), at: "2026-01-31T16:00:00Z"),
            context("yesterday"), repeated, repeated, count(usage(200, 150, 50, 50), at: "2026-04-30T15:59:59.123Z"),
            #"{"type":"event_msg","payload":{"type":"task_started","turn_id":"today"}}"# + "\n",
            count(usage(252, 190, 76, 62), at: "2026-04-30T16:00:00Z")
        ].joined()
        try Data(log.utf8).write(to: file)
        let first = await meter.read(now: now, timeZone: zone)
        precondition(!first.report.partial && first.report.sessions.count == 1, "Unexpected filtered report: \(first.report)")
        let row = first.report.sessions[0]
        precondition(row.title == "用量 汇总" && row.project == "项目 A" && first.report.today == "2026-05-01")
        precondition(row.turns.map(\.id) == ["today", "yesterday", "edge"])
        precondition(row.turns.map(\.day) == ["2026-05-01", "2026-04-30", "2026-02-01"])
        precondition(row.turns.map(\.tokens) == [52, 80, 20], "Use cumulative differences and do not charge a duplicate")
        precondition(row.turns.map(\.input) == [40, 68, 12] && row.turns.map(\.cached) == [26, 25, 5])
        precondition(row.turns.map(\.output) == [12, 12, 8] && row.turns[0].title == "分类 明细")
        precondition(row.turns[1].timestamp % 1000 == 123)
        let stable = await meter.read(now: now, timeZone: zone)
        precondition(stable.revision == first.revision)
        let utc = await meter.read(now: now, timeZone: .gmt)
        precondition(utc.report.sessions[0].turns.map(\.day) == ["2026-04-30", "2026-04-30"])
        precondition(utc.revision != first.revision)

        let next = count(usage(285, 210, 82, 75))
        try append(String(next.dropLast(7)), to: file)
        let uncommitted = await meter.read(now: now, timeZone: zone)
        precondition(uncommitted.report == first.report)
        try append(String(next.suffix(7)), to: file)
        let appended = await meter.read(now: now, timeZone: zone)
        let update = SessionUsageMeter.Update(appended.report, revision: appended.revision, replacing: first.report)
        precondition(update.removed == [] && update.sessions == appended.report.sessions)
        let encoded = try JSONEncoder().encode(update)
        let decoded = try JSONDecoder().decode(SessionUsageMeter.Update.self, from: encoded)
        precondition(decoded.revision == appended.revision && decoded.removed == [] && decoded.sessions == update.sessions)
        let unchanged = SessionUsageMeter.Update(appended.report, revision: appended.revision, replacing: appended.report)
        precondition(unchanged.sessions.isEmpty && unchanged.removed == [])
        let latest = appended.report.sessions[0].turns[0]
        precondition(latest.tokens == 85 && latest.input == 60 && latest.cached == 32 && latest.output == 25)
        try append(next + context("future") + count(usage(305), at: "2026-05-02T12:00:00Z"), to: file)
        let filtered = await meter.read(now: now, timeZone: zone)
        precondition(filtered.revision == appended.revision, "Duplicates and future dates must not move the visible revision")

        let trimmed = [
            header, context("partial"), count(usage(1050, 820, 410, 230), last: usage(50, 20, 10, 30)),
            count(usage(1070, 830, 416, 240))
        ].joined()
        try Data(trimmed.utf8).write(to: file, options: .atomic)
        let compacted = await meter.read(now: now, timeZone: zone)
        precondition(compacted.report.partial && compacted.report.sessions[0].turns.count == 1)
        let retained = compacted.report.sessions[0].turns[0]
        precondition(retained.tokens == 70 && retained.input == 30 && retained.cached == 16 && retained.output == 40)
        let missing = [
            header, context("unattributed"), count(usage(1500, 1200, 400, 300)),
            context("no-cache"), count(usage(1550, 1230, nil, 320)),
            context("total-only"), count(usage(1590), at: "2026-05-01T01:01:00Z")
        ].joined()
        try Data(missing.utf8).write(to: file)
        let incomplete = await meter.read(now: now, timeZone: zone)
        let turns = incomplete.report.sessions[0].turns
        precondition(incomplete.report.partial && turns.map(\.tokens) == [40, 50])
        precondition(turns[0].input == nil && turns[0].cached == nil && turns[0].output == nil)
        precondition(turns[1].input == 30 && turns[1].cached == nil && turns[1].output == 20)

        let fork = [
            #"{"type":"session_meta","payload":{"id":"\#(id)","forked_from_id":"parent","subagent_history_start_ordinal":3}}"# + "\n",
            context("inherited"), count(old, last: old),
            context("owned"), count(usage(24), last: usage(24))
        ].joined()
        try Data(fork.utf8).write(to: file)
        sql(database, "UPDATE threads SET originator='switchly_remote', thread_source=NULL, name='', cwd='' WHERE id='\(id)'")
        let own = await meter.read(now: now, timeZone: zone)
        precondition(!own.report.partial && own.report.sessions.map(\.title) == ["备用名称"])
        precondition(own.report.sessions[0].turns.map(\.tokens) == [24], "Copied parent totals must stay with the parent")
        precondition(own.report.sessions[0].project == "未归入项目")

        let overnight = [
            header, context("overnight"), count(old, last: old, at: "2026-04-30T15:59:00Z"),
            count(usage(170, 120, 40, 50), at: "2026-04-30T16:02:00Z")
        ].joined()
        try Data(overnight.utf8).write(to: file)
        let slices = await meter.read(now: now, timeZone: zone).report.sessions[0].turns
        precondition(slices.map(\.day) == ["2026-05-01", "2026-04-30"] && slices.map(\.tokens) == [70, 100])
        let combined = SessionUsageRow.combined(slices)
        precondition(combined.count == 1 && combined[0].tokens == 170 && combined[0].cached == 40)
        precondition(combined[0].input == 120 && combined[0].output == 50)
        precondition(SessionUsageRow.combined(slices.filter { $0.day >= "2026-05-01" })[0].tokens == 70)

        sql(database, "UPDATE threads SET archived=1 WHERE id='\(id)'")
        let empty = await meter.read(now: now, timeZone: zone)
        precondition(empty.report.sessions.isEmpty && !empty.report.partial)
        let removed = SessionUsageMeter.Update(empty.report, revision: empty.revision, replacing: appended.report)
        precondition(removed.removed == [id] && removed.sessions.isEmpty)
        let full = try await meter.encodedUpdate(since: "old", incremental: true)!
        let snapshot = try JSONDecoder().decode(SessionUsageMeter.Update.self, from: full)
        precondition(snapshot.removed == nil && snapshot.sessions.isEmpty)
        let same = try await meter.encodedUpdate(since: snapshot.revision, incremental: true)
        precondition(same == nil)
        print("Session usage offline checks passed")
    }
}
