import Foundation

enum RemoteCodexError: LocalizedError {
    case disconnected, timeout, detail(String), unconfirmed(String)

    var errorDescription: String? {
        switch self {
        case .disconnected: "桌面连接已变化，请核对原对话"
        case .timeout: "桌面未响应，请核对原对话"
        case .detail(let message), .unconfirmed(let message): message
        }
    }
}

// All queries use DesktopIndex's read-only connection. Never take ownership of a desktop turn.
extension DesktopIndex {
    static let history = "thread_history_1.sqlite"
    static let visible = """
        archived=0 AND ((originator='Codex Desktop' AND thread_source='user')
        OR (originator='switchly_remote' AND coalesce(thread_source,'user')='user'))
        """
    struct Thread: Sendable {
        var id: String
        var name: String
        var preview: String
        var directory: String
        var project: String
        var updated: Int
        var model: String?
        var depth: String?
    }

    func threads(offset: Int = 0, id: String? = nil) -> [Thread] {
        let filter = id == nil ? "" : "AND id=?"
        return rows("state_5.sqlite", """
            SELECT id,substr(coalesce(nullif(name,''),title),1,1024),substr(coalesce(preview,first_user_message),1,2048),
                   cwd,project_id,updated_at,model,reasoning_effort FROM threads WHERE \(Self.visible) \(filter)
            ORDER BY updated_at DESC,id DESC LIMIT 61 OFFSET \(offset)
            """, id).compactMap { row in
                guard UUID(uuidString: row[0]) != nil else { return nil }
                return Thread(id: row[0], name: row[1], preview: row[2], directory: row[3], project: row[4],
                              updated: Int(row[5]) ?? 0, model: row[6].isEmpty ? nil : row[6],
                              depth: row[7].isEmpty || row[7] == "disabled" ? nil : row[7])
            }
    }

    func historyPage(_ thread: String, before: Int64) -> [[String]] {
        let active = Self.historyID(thread, rollout: file(thread))
        return rows(Self.history, """
            SELECT rollout_ordinal,CASE WHEN length(item_json)<12000000 THEN item_json ELSE
            json_object('id',item_id,'type',item_type,'archived',json('true')) END,turn_id
            FROM thread_items WHERE thread_id IN (?1,?2) AND rollout_ordinal<\(before)
            AND item_type IN ('userMessage','agentMessage','commandExecution','contextCompaction',
              'fileChange','imageGeneration','imageView','mcpToolCall','subAgentActivity','plan',
              'dynamicToolCall','collabAgentToolCall','webSearch')
            ORDER BY rollout_ordinal DESC LIMIT 101
            """, thread, active)
    }

    func userItems(_ id: String, rollout: URL, since: Int64, through: Int64) -> [[String]] {
        let active = Self.historyID(id, rollout: rollout)
        return rows(Self.history, """
            SELECT item_id,turn_id,item_json FROM thread_items WHERE thread_id IN (?1,?2) AND item_type='userMessage'
              AND created_at_ms BETWEEN \(since) AND \(through) ORDER BY rollout_ordinal DESC LIMIT 8
            """, id, active)
    }

    func answerItems(_ id: String, rollout: URL, turn: String) -> [[String:Any]] {
        let active = Self.historyID(id, rollout: rollout)
        return rows(Self.history, """
            SELECT item_json FROM thread_items
            WHERE thread_id IN (?1,?2) AND turn_id=?3 AND item_type='userMessage'
              AND length(item_json)<1048576 AND instr(item_json,'send_user_message_question_reply')>0
            ORDER BY rollout_ordinal DESC LIMIT 16
            """, id, active, turn).compactMap {
                try? JSONSerialization.jsonObject(with: Data($0[0].utf8)) as? [String:Any]
            }
    }

    func queue(_ id: String, since: Int64? = nil, through: Int64 = .max) -> [RemoteQueueEntry] {
        let period = since.map { "AND created_at_ms BETWEEN \($0) AND \(through)" } ?? ""
        return rows("queue_1.sqlite", """
            SELECT id,payload_json FROM queued_items WHERE thread_id=?
            \(period) ORDER BY queue_order,created_at_ms
            """, id).compactMap { row in
                guard let payload = try? JSONSerialization.jsonObject(with: Data(row[1].utf8)) as? [String:Any] else { return nil }
                var entry = payload["item"] as? [String:Any] ?? payload["message"] as? [String:Any] ?? payload
                entry["id"] = row[0]
                if entry["input"] == nil { entry["input"] = entry["inputs"] ?? entry["content"] }
                if entry["input"] == nil { entry["input"] = entry["user_input"] ?? entry["userInput"] }
                entry["clientUserMessageId"] = entry["clientUserMessageId"] ?? entry["client_user_message_id"]
                return RemoteQueueEntry(entry)
            }
    }

    func latest(_ thread: String) -> [String]? {
        rows(Self.history, """
            SELECT turn_id,status,started_at,duration_ms,substr(error_json,1,4096)
            FROM thread_turns WHERE thread_id=? ORDER BY rollout_ordinal DESC LIMIT 1
            """, thread).first
    }
}
