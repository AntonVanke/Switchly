import Darwin
import Foundation
import SQLite3

// Desktop-owned chats do not send their deltas to Switchly. Read only the event
// timestamps and model names. A process-wide delta is ambiguous during overlap.
struct GenerationSpeedEvents {
    private let path: String
    private var lastVersion: String?
    private var latest: GenerationStream.Reading?

    init(home: URL) {
        let resolved = realpath(home.path, nil)
        defer { free(resolved) }
        path = (resolved.map { String(cString: $0) } ?? home.path) + "/logs_2.sqlite"
    }

    private static func version(_ file: String) -> String? {
        var st = stat()
        guard lstat(file, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG, st.st_uid == getuid() else { return nil }
        return "\(st.st_ino):\(st.st_mtimespec.tv_sec):\(st.st_mtimespec.tv_nsec)"
    }

    mutating func read(at ms: Int64) -> GenerationStream.Reading? {
        guard let version = Self.version(path) else { return nil }
        let stamp = version + (Self.version(path + "-wal") ?? "")
        if stamp == lastVersion {
            guard let latest, (0...1500).contains(ms - latest.at) else { return nil }
            return latest
        }
        var db: OpaquePointer?
        defer { if let db { sqlite3_close(db) } }
        let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX | SQLITE_OPEN_NOFOLLOW
        guard sqlite3_open_v2(path, &db, flags, nil) == SQLITE_OK else { return nil }
        let query = """
            WITH events AS (
              SELECT id, ts, ts_nanos, ts*1000 + ts_nanos/1000000 AS ms, process_uuid,
                CASE WHEN target='codex_app_server::outgoing_message' THEN 0
                     WHEN instr(feedback_log_body,'output_item_done')>0 THEN -1 ELSE 1 END AS kind,
                CASE WHEN instr(feedback_log_body,' model=')>0 THEN
                  substr(feedback_log_body,instr(feedback_log_body,' model=')+7,97) END AS label
              FROM logs WHERE ts>=? AND process_uuid IS NOT NULL AND (
                (target='codex_app_server::outgoing_message'
                 AND feedback_log_body LIKE 'app-server event: item/agentMessage/delta%')
                OR (target='codex_core::stream_events_utils'
                    AND instr(feedback_log_body,'Output item item_type="message"')>0))
            )
            SELECT process_uuid,ms,kind,
              CASE WHEN kind=1 THEN substr(label,1,min(instr(label||' ',' '),instr(label||'}','}'))-1) END
            FROM events ORDER BY ts,ts_nanos,id LIMIT 16001
            """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, query, -1, &stmt, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, ms / 1000 - 90)
        var open = [String:Int]()
        var streams = [String:GenerationStream.Window]()
        var count = 0
        var result = sqlite3_step(stmt)
        while result == SQLITE_ROW {
            count += 1
            guard count <= 16_000, let raw = sqlite3_column_text(stmt,0) else { return nil }
            let key = String(cString:raw)
            let at = sqlite3_column_int64(stmt,1)
            let kind = sqlite3_column_int(stmt,2)
            if kind == 0 {
                if at >= ms - 5000 { streams[key]?.append(at) }
            } else {
                let depth = max(0,(open[key] ?? 0) + Int(kind))
                open[key] = depth
                streams[key] = nil
                if kind == 1, depth == 1, let value = sqlite3_column_text(stmt,3) {
                    let model = String(cString:value)
                    if !model.isEmpty, model.utf8.count <= 96,
                       model.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0)
                           || (97...122).contains($0) || [45,46,58,95].contains($0) }) {
                        streams[key] = GenerationStream.Window(model:model, item:key)
                    }
                }
            }
            result = sqlite3_step(stmt)
        }
        guard result == SQLITE_DONE else { return nil }
        lastVersion = stamp
        latest = streams.values.compactMap { $0.reading(at:ms) }.max { $0.at < $1.at }
        return latest
    }
}
