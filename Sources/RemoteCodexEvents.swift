import Foundation

extension RemoteCodex {
    private func publish(_ thread: String, state: String? = nil, item: Object? = nil, resolved: String? = nil) {
        changed(thread)
        if let state { liveState[thread] = state }
        var event: Object = ["event": "thread", "threadId": thread]
        let waiting = prompts.values.contains { $0.thread == thread } || cards.values.contains { $0.thread == thread }
        event["state"] = waiting ? "waiting" : liveState[thread]
        event["turnId"] = turns[thread]
        addClock(to: &event, thread: thread)
        event["item"] = item
        event["resolved"] = resolved
        emit(event)
    }

    private func clearTurn(_ thread: String, _ state: String) {
        onGeneration(.end(thread: thread))
        if let turn = turns.removeValue(forKey: thread) { completedTurns[thread] = turn }
        cards = cards.filter { $0.value.thread != thread }
        partials[thread] = nil
        lastDelta[thread] = nil
        for (key, value) in prompts where value.thread == thread {
            prompts[key] = nil
            publish(thread, state: state, resolved: key)
        }
        publish(thread, state: state)
        releaseIfIdle(thread)
    }

    func receive(_ message: Object, session: RemoteCodexSession) {
        guard let method = message["method"] as? String else { return }
        let p = message["params"] as? Object ?? [:]
        if let id = message["id"] {
            if !prompt(method, id: id, p), !sharedDaemon {
                try? session.send(["id": id, "error": ["code": -32601, "message": "Unsupported client request"]])
            }
            return
        }
        guard let thread = p["threadId"] as? String else { return }
        if let turn = p["turnId"] as? String, turn == completedTurns[thread] { return }
        switch method {
        case "thread/queue/changed":
            queueChanged(session, thread)
        case "thread/status/changed":
            guard let status = p["status"] as? Object else { return }
            switch status["type"] as? String {
            case "active": publish(thread, state: Content.state(p))
            case "systemError": clearTurn(thread, "failed")
            case "idle":
                if liveState[thread] != "paused", liveState[thread] != "failed" { clearTurn(thread, "idle") }
            default: break
            }
        case "thread/closed":
            detach(thread)
            if turns[thread] != nil { clearTurn(thread, "idle") }
        case "thread/deleted", "thread/archived":
            detach(thread)
            clearTurn(thread, "idle")
        case "turn/started":
            guard let turn = p["turn"] as? Object, let started = turn["id"] as? String else { return }
            if completedTurns[thread] == started { completedTurns[thread] = nil }
            cards = cards.filter { $0.value.thread != thread || $0.value.turn == turn["id"] as? String }
            turns[thread] = started
            clocks[thread] = RemoteTaskClock(turn, prior: clocks[thread], fallback: Date().timeIntervalSince1970)
            publish(thread, state: "running")
        case "turn/completed":
            guard let turn = p["turn"] as? Object else { return }
            if let active = turns[thread], turn["id"] as? String != active { return }
            clocks[thread] = RemoteTaskClock(turn, prior: clocks[thread])
            completedTurns[thread] = turn["id"] as? String
            clearTurn(thread, Content.state([:], latestTurn: turn))
        case "item/started", "item/completed":
            guard let item = p["item"] as? Object else { return }
            if item["type"] as? String == "userMessage" { acknowledgeQueue(thread, items: [item]) }
            if method == "item/completed", let id = item["id"] as? String {
                partials[thread]?[id] = nil
                if item["type"] as? String == "agentMessage" {
                    onGeneration(.complete(thread: thread, item: id, tokens: p["contentTokenCount"] as? Int))
                }
            }
            if item["type"] as? String == "reasoning" {
                publish(thread, state: method == "item/started" ? "thinking" : "running")
            }
            if let replies = Content.questionReplies(item) {
                for reply in replies {
                    let key = thread + "/" + reply.call
                    cards[key] = nil
                    publish(thread, state: "running", resolved: key)
                }
                return
            }
            for var row in Content.item(item, thread: thread, resources: resources) {
                if row["kind"] as? String == "question", let call = row["id"] as? String,
                   item["delivery"] as? String == "async", let questions = row["questions"] as? [Object],
                   let turn = p["turnId"] as? String, turn == turns[thread] {
                    let key = thread + "/" + call
                    cards[key] = Card(thread: thread, call: call, turn: turn, questions: questions, fromService: true)
                    row["requestId"] = key
                }
                publish(thread, state: "running", item: row)
            }
        case "item/agentMessage/delta":
            guard let key = p["itemId"] as? String, let delta = p["delta"] as? String else { return }
            if !delta.isEmpty { onGeneration(.delta(thread: thread, item: key, model: generatingModel(thread))) }
            if (partials[thread]?[key]?.utf8.count ?? 0) >= 256_000 { return }
            partials[thread, default: [:]][key, default: ""] += delta
            let now = ProcessInfo.processInfo.systemUptime
            if now - (lastDelta[thread] ?? 0) >= 0.12 {
                lastDelta[thread] = now
                let row: Object = ["id": key, "kind": "assistant", "text": partials[thread]?[key] ?? ""]
                publish(thread, state: "running", item: Content.assistant(row, thread: thread, resources: resources, streaming: true))
            }
        case "item/mcpToolCall/progress":
            if let text = p["message"] as? String, let key = p["itemId"] as? String {
                publish(thread, state: "running", item: ["id": key, "kind": "activity", "text": Content.clip(text)])
            }
        case "error":
            let retry = p["willRetry"] as? Bool == true
            let message = Content.clip((p["error"] as? Object)?["message"], 1200)
            publish(thread, state: retry ? "reconnecting" : "failed", item: [
                "id": "failure-" + (p["turnId"] as? String ?? thread), "kind": retry ? "activity" : "error",
                "title": retry ? "正在重连" : "执行失败", "text": message
            ])
        case "serverRequest/resolved":
            guard let id = p["requestId"], let key = key(for: id, thread: thread) else { return }
            prompts[key] = nil
            publish(thread, state: "running", resolved: key)
        default: break
        }
    }

    private func key(for id: Any, thread: String) -> String? {
        prompts.first { entry in
            guard entry.value.thread == thread else { return false }
            if let value = id as? Int { return entry.value.id as? Int == value }
            if let value = id as? String { return entry.value.id as? String == value }
            return false
        }?.key
    }

    private func prompt(_ method: String, id: Any, _ params: Object) -> Bool {
        guard let thread = params["threadId"] as? String, let turn = params["turnId"] as? String,
              completedTurns[thread] != turn else { return false }
        let request = key(for: id, thread: thread) ?? UUID().uuidString
        var item: Object = ["id": "prompt-" + request, "requestId": request]
        switch method {
        case "item/tool/requestUserInput":
            guard let questions = params["questions"] as? [Object], !questions.isEmpty,
                  !questions.contains(where: { $0["isSecret"] as? Bool == true }) else { return false }
            item["kind"] = "question"
            item["text"] = "等待回答"
            item["questions"] = questions.map { q -> Object in
                var value: Object = [
                    "id": q["id"] as? String ?? "",
                    "header": Content.clip(q["header"], 120), "question": Content.clip(q["question"])
                ]
                if let options = q["options"] as? [Object] {
                    value["options"] = options.map { ["label": Content.clip($0["label"]), "description": Content.clip($0["description"])] }
                }
                value["multi"] = q["multi"] as? Bool ?? false
                return value
            }
        case "item/commandExecution/requestApproval", "item/fileChange/requestApproval":
            let command = params["command"] as? String
            let isFile = method == "item/fileChange/requestApproval"
            let sessionGrant = params["grantRoot"] is String
            let decisions = (params["availableDecisions"] as? [Any] ?? ["accept", "decline", "cancel"])
                .compactMap { $0 as? String }.filter { ["accept", "decline", "cancel"].contains($0) && !($0 == "accept" && sessionGrant) }
            guard !decisions.isEmpty, isFile || command != nil else { return false }
            item["kind"] = "approval"
            item["title"] = sessionGrant ? "请在 Mac 上确认目录授权" : isFile ? "允许修改文件？" : "允许执行此命令？"
            item["text"] = Content.clip(params["reason"], 2000)
            var details = [params["cwd"] as? String, params["grantRoot"] as? String, command].compactMap { $0 }
            for key in ["additionalPermissions", "networkApprovalContext"] {
                if let extra = params[key] as? Object, let bytes = try? JSONSerialization.data(withJSONObject: extra, options: [.sortedKeys, .withoutEscapingSlashes]) {
                    details.append(String(decoding: bytes, as: UTF8.self))
                }
            }
            item["detail"] = details.joined(separator: "\n")
            item["decisions"] = decisions
        default: return false
        }
        turns[thread] = turn
        prompts[request] = Prompt(id: id, thread: thread, turn: turn, item: item)
        publish(thread, state: "waiting", item: item)
        return true
    }

    func answer(_ session: RemoteCodexSession, _ params: Object) async throws -> Object {
        guard let key = params["requestId"] as? String, let pending = prompts[key],
              params["threadId"] as? String == pending.thread, turns[pending.thread] == pending.turn else {
            throw RemoteCodexError.detail("此请求已结束或已在其他设备处理")
        }
        let result: Object
        if let questions = pending.item["questions"] as? [Object] {
            let input = params["answers"] as? [String: [String]] ?? [:]
            var replies: Object = [:]
            for q in questions {
                guard let id = q["id"] as? String, let choices = input[id], !choices.isEmpty,
                      choices.allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else {
                    throw RemoteCodexError.detail("请回答所有问题")
                }
                replies[id] = ["answers": choices]
            }
            result = ["answers": replies]
        } else {
            guard let decision = params["decision"] as? String,
                  (pending.item["decisions"] as? [String])?.contains(decision) == true else {
                throw RemoteCodexError.detail("此选项不可用")
            }
            result = ["decision": decision]
        }
        prompts[key] = nil
        try await session.reply(id: pending.id, result: result)
        if turns[pending.thread] == pending.turn {
            publish(pending.thread, state: "running", resolved: key)
        }
        return [:]
    }
}
