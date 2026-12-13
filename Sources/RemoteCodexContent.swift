import Foundation

enum RemoteCodexContent {
    typealias Object = [String: Any]
    static let maximumAttachmentBytes = 8 * 1024 * 1024

    static func clip(_ value: Any?, _ limit: Int = 24_000) -> String {
        guard let s = value as? String else { return "" }
        return s.utf8.count <= limit ? s : String(decoding: s.utf8.prefix(limit), as: UTF8.self) + "…"
    }

    private static func filenames(_ entries: [Object]) -> [String] {
        var seen = Set<String>()
        return entries.compactMap { entry in
            guard let path = entry["path"] as? String ?? entry["name"] as? String,
                  !path.isEmpty, seen.insert(path).inserted else { return nil }
            return clip((path as NSString).lastPathComponent, 256)
        }
    }

    static func item(_ source: Object) -> [Object] {
        guard let type = source["type"] as? String, let id = source["id"] as? String else { return [] }
        let status = source["status"] as? String
        let label = ["inProgress": "执行中", "completed": "已完成", "failed": "失败", "declined": "已拒绝"]
        func activity(_ title: String, _ detail: String = "", category: String? = nil, files: [String] = []) -> [Object] {
            var row: Object = ["id": id, "kind": "activity", "title": title, "text": label[status ?? ""] ?? title,
                               "detail": detail]
            row["category"] = category
            if !files.isEmpty { row["files"] = files }
            return [row]
        }
        switch type {
        case "userMessage":
            var lines: [String] = []
            var images: [Object] = []
            for (index, entry) in (source["content"] as? [Object] ?? []).enumerated() {
                switch entry["type"] as? String {
                case "text": lines.append(clip(entry["text"], 128_000))
                case "image":
                    if let url = entry["url"] as? String, url.utf8.count < 11_500_000,
                       ["png", "jpeg", "gif", "webp"].contains(where: { url.hasPrefix("data:image/\($0);base64,") }) {
                        images.append(["id": "\(id).\(index)", "kind": "image", "text": "图片", "src": url])
                    } else { lines.append("[图片]") }
                case "localImage": lines.append("[图片]")
                case "audio", "localAudio": lines.append("[音频]")
                case "mention", "skill": lines.append("@" + clip(entry["name"], 100))
                default: break
                }
            }
            let body = clip(lines.joined(separator: "\n"), 128_000)
            if !body.isEmpty { images.insert(["id": id, "kind": "user", "text": body], at: 0) }
            return images
        case "agentMessage":
            return questionItems(source, id: id)
        case "plan": return activity("计划", clip(source["text"]))
        case "commandExecution":
            let detail = [clip(source["command"], 4096), clip(source["aggregatedOutput"], 12_000)]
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
            let diff = files.prefix(15).map { clip($0["path"], 512) + "\n" + clip($0["diff"], 4096) }
            return activity("修改 \(files.count) 个文件", clip(diff.joined(separator: "\n\n")),
                            category: "change", files: filenames(files))
        case "mcpToolCall", "dynamicToolCall":
            return activity("调用工具", [source["server"], source["tool"]].compactMap { $0 as? String }.joined(separator: " · "))
        case "collabAgentToolCall", "subAgentActivity": return activity("子智能体", clip(source["tool"] ?? source["kind"]))
        case "webSearch": return activity("搜索网页", clip(source["query"]))
        case "contextCompaction": return activity("压缩上下文")
        case "imageGeneration":
            if let data = source["result"] as? String, !data.isEmpty, data.utf8.count < 11_500_000 {
                return [["id": id, "kind": "image", "text": "生成的图片", "src": "data:image/png;base64," + data]]
            }
            return activity("生成图片")
        case "imageView": return activity("查看图片")
        default: return []
        }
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
        guard files.count <= 16 else { throw RemoteCodexError.detail("一次最多附加 16 个文件") }
        var remaining = maximumAttachmentBytes
        var inputs: [Object] = []
        let directory = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        do {
            for (index, file) in files.enumerated() {
                guard let name = file["name"] as? String, !name.isEmpty, name.utf8.count <= 200,
                      let encoded = file["data"] as? String, let data = Data(base64Encoded: encoded),
                      data.count <= remaining else { throw RemoteCodexError.detail("请检查附件，合计不能超过 8 MB") }
                remaining -= data.count
                let ext = (name as NSString).pathExtension.lowercased()
                if let mime = ["png":"png", "jpeg":"jpeg", "jpg":"jpeg", "gif":"gif", "webp":"webp"][ext] {
                    inputs.append(["type": "image", "url": "data:image/\(mime);base64,\(encoded)"])
                    continue
                }
                guard ["pdf", "csv", "txt", "md", "markdown", "json"].contains(ext) else {
                    throw RemoteCodexError.detail("不支持该附件格式")
                }
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                        attributes: [.posixPermissions: 0o700])
                let filename = name.replacingOccurrences(of: #"[^\p{L}\p{N}._-]"#, with: "_", options: .regularExpression)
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
