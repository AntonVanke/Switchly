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
        rows(Self.history, """
            SELECT rollout_ordinal,CASE WHEN length(item_json)<12000000 THEN item_json ELSE
            json_object('id',item_id,'type',item_type,'archived',json('true')) END
            FROM thread_items WHERE thread_id=? AND rollout_ordinal<\(before)
            AND item_type IN ('userMessage','agentMessage','commandExecution','contextCompaction',
              'fileChange','imageGeneration','imageView','mcpToolCall','subAgentActivity','plan',
              'dynamicToolCall','collabAgentToolCall','webSearch')
            ORDER BY rollout_ordinal DESC LIMIT 101
            """, thread)
    }

    func userItems(_ id: String, since: Int64) -> [[String]] {
        rows(Self.history, """
            SELECT item_id,turn_id,item_json FROM thread_items WHERE thread_id=? AND item_type='userMessage'
              AND created_at_ms>=\(since) ORDER BY rollout_ordinal DESC LIMIT 4
            """, id)
    }

    func queue(_ id: String) -> [RemoteQueueEntry] {
        rows("queue_1.sqlite", """
            SELECT id,payload_json FROM queued_items WHERE thread_id=? ORDER BY queue_order,created_at_ms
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

    // Return only a reason. Never export log bodies, identifiers or account data to the phone.
    func pauseReason() -> String? {
        let since = Int(rows(Self.history, """
            SELECT max(completed_at) FROM thread_turns WHERE status='completed' AND final_agent_item_id IS NOT NULL
            """).first?.first ?? "") ?? 0
        let signal = rows("logs_2.sqlite", """
            SELECT ts,CASE WHEN target='codex_core::responses_retry' THEN 'capacity' ELSE 'login' END
            FROM logs WHERE ts>=\(since) AND (
              (target='codex_core::responses_retry' AND (instr(feedback_log_body,'server_overloaded')>0
                OR instr(feedback_log_body,'serverOverloaded')>0 OR instr(feedback_log_body,'model is at capacity')>0))
              OR (target IN ('codex_models_manager::manager','codex_http_client::client','codex_core::client')
                AND (instr(feedback_log_body,'token_revoked')>0 OR instr(feedback_log_body,'invalid_grant')>0
                     OR instr(feedback_log_body,'401 Unauthorized')>0)))
            ORDER BY ts DESC,ts_nanos DESC,id DESC LIMIT 1
            """).first
        guard let signal else { return nil }
        if signal[1] == "login" { return "桌面登录状态异常，手机已暂停提交，请在 Mac 核对登录" }
        return "模型服务繁忙，手机已暂停提交，等待桌面任务恢复"
    }
}
