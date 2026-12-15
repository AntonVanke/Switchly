import Foundation

enum RemoteCodexContent {
    typealias Object = [String: Any]

    static func clip(_ value: Any?, _ limit: Int = 24_000) -> String {
        guard let s = value as? String else { return "" }
        if s.utf8.count <= limit { return s }
        var end = s.utf8.index(s.startIndex, offsetBy: limit)
        while end > s.startIndex && s.utf8[end] & 0xc0 == 0x80 { end = s.utf8.index(before: end) }
        return String(s[..<end]) + "…"
    }

    private static func filenames(_ entries: [Object]) -> [String] {
        var seen = Set<String>()
        return entries.compactMap { entry in
            guard let path = entry["path"] as? String ?? entry["name"] as? String,
                  !path.isEmpty, seen.insert(path).inserted else { return nil }
            return clip((path as NSString).lastPathComponent, 256)
        }
    }

    static func item(_ source: Object, thread: String = "", resources: RemoteCodexResources? = nil,
                     directory: String = "") -> [Object] {
        guard let type = source["type"] as? String, let id = source["id"] as? String else { return [] }
        let status = source["status"] as? String
        let label = ["inProgress": "执行中", "completed": "已完成", "failed": "失败", "declined": "已拒绝"]
        func activity(_ title: String, _ detail: String = "", category: String? = nil, files: [String] = []) -> [Object] {
            var row: Object = ["id": id, "kind": "activity", "title": title, "text": label[status ?? ""] ?? title,
                               "detail": detail]
            row["category"] = category
            if let resources, detail.utf8.count > 480 || detail.prefix(480).filter({ $0 == "\n" }).count >= 6 {
                row["detailKey"] = resources.detail(detail, thread: thread)
                row["detail"] = category == "change" ? files.joined(separator: " · ")
                    : clip(String(detail.prefix(while: { !$0.isNewline })), 160)
            }
            if !files.isEmpty { row["files"] = files }
            return [row]
        }
        switch type {
        case "userMessage":
            return userMessage(source, id: id, thread: thread, resources: resources)
        case "agentMessage":
            return questionItems(source, id: id).map { row in
                guard let resources, row["kind"] as? String == "assistant" else { return row }
                return assistant(row, thread: thread, resources: resources, directory: directory)
            }
        case "plan": return activity("计划", clip(source["text"]))
        case "commandExecution":
            let detail = [clip(source["command"], 4096), clip(source["aggregatedOutput"], 128_000)]
                .filter { !$0.isEmpty }.joined(separator: "\n\n")
            if let actions = source["commandActions"] as? [Object], !actions.isEmpty,
               actions.allSatisfy({ $0["type"] as? String == "read" }) {
                let files = filenames(actions)
                let title = files.isEmpty ? "读取文件" : "读取 \(files.count) 个文件"
                return activity(title, detail, category: "read", files: files)
            }
            return activity("运行命令", detail, category: "command")
        case "fileChange":
            let files = source["changes"] as? [Object] ?? []
            var diff = ""
            for file in files.prefix(100) where diff.utf8.count < 256_000 {
                let name = (file["path"] as? String ?? "") as NSString
                if !diff.isEmpty { diff += "\n\n" }
                diff += clip(name.lastPathComponent, 512) + "\n" + clip(file["diff"], 256_000 - diff.utf8.count)
            }
            return activity("修改 \(files.count) 个文件", clip(diff, 256_000),
                            category: "change", files: filenames(files))
        case "mcpToolCall", "dynamicToolCall":
            return activity("调用工具", [source["server"], source["tool"]].compactMap { $0 as? String }.joined(separator: " · "))
        case "collabAgentToolCall", "subAgentActivity": return activity("子智能体", clip(source["tool"] ?? source["kind"]))
        case "webSearch": return activity("搜索网页", clip(source["query"]))
        case "contextCompaction": return activity("压缩上下文")
        case "imageGeneration":
            if let key = resources?.image(source, thread: thread) {
                return [["id": id, "kind": "image", "text": "生成的图片", "resource": key]]
            }
            return activity("生成图片")
        case "imageView":
            var rows = activity("查看图片", category: "image")
            rows[0]["resource"] = resources?.image(source, thread: thread)
            if status == nil { rows[0]["text"] = "已完成" }
            return rows
        default: return []
        }
    }

    enum SubmissionIssue: Sendable {
        case quota, capacity, login

        var message: String {
            switch self {
            case .quota: "本轮账号额度已用尽，请切换账号或等待额度重置"
            case .capacity: "当前模型繁忙"
            case .login: "桌面登录已失效，请在 Mac 重新登录"
            }
        }
    }

    static func submissionIssue(_ error: Object) -> SubmissionIssue? {
        let info = error["codexErrorInfo"] ?? error["codex_error_info"]
        let codes = [info, error["code"], error["type"]].compactMap { $0 as? String }
            .map { $0.lowercased().replacingOccurrences(of: "_", with: "") }
        let text = clip(error["message"], 4096).lowercased()
        if codes.contains(where: { ["usagelimitexceeded", "insufficientquota", "quotaexceeded"].contains($0) }) ||
            text.contains("usage_limit_exceeded") || text.contains("insufficient_quota") ||
            text.contains("hit your usage limit") || text.contains("exceeded your current quota") {
            return .quota
        }
        if codes.contains("tokenrevoked") || codes.contains("invalidgrant") { return .login }
        if codes.contains("serveroverloaded") || text.contains("model is at capacity") || text.contains("server_overloaded") {
            return .capacity
        }
        return nil
    }

    static func failureMessage(_ error: Object) -> String {
        if let issue = submissionIssue(error) { return issue.message }
        let message = clip(error["message"], 1200)
        return message.isEmpty ? "任务执行失败" : message
    }

    static func state(_ thread: Object, latestTurn: Object? = nil) -> String {
        let status = thread["status"] as? Object
        switch status?["type"] as? String {
        case "active": return (status?["activeFlags"] as? [String] ?? []).isEmpty ? "running" : "waiting"
        case "systemError": return "failed"
        default: break
        }
        switch latestTurn?["status"] as? String {
        case "inProgress": return "running"
        case "interrupted": return "paused"
        case "failed": return "failed"
        default: return "idle"
        }
    }

    static func attachmentInputs(_ files: [Object], root: URL) throws -> [Object] {
        guard !files.isEmpty else { return [] }
        var inputs: [Object] = []
        let directory = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        do {
            for (index, file) in files.enumerated() {
                guard let name = file["name"] as? String, !name.isEmpty,
                      let encoded = file["data"] as? String, let data = Data(base64Encoded: encoded) else {
                    throw RemoteCodexError.detail("附件内容不完整")
                }
                let ext = (name as NSString).pathExtension.lowercased()
                if let mime = ["png":"png", "jpeg":"jpeg", "jpg":"jpeg", "gif":"gif", "webp":"webp"][ext] {
                    inputs.append(["type": "image", "url": "data:image/\(mime);base64,\(encoded)"])
                    continue
                }
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                        attributes: [.posixPermissions: 0o700])
                let filename = RemoteUpload.filename(name)
                let target = directory.appendingPathComponent("\(index + 1)-" + filename)
                try data.write(to: target, options: .withoutOverwriting)
                inputs.append(["type": "text", "text": "\n附件路径 \(target.path)", "text_elements": [String]()])
            }
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
        return inputs
    }
}
