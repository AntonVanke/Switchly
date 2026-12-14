import Foundation

struct RemoteQueueEntry {
    typealias Object = [String: Any]
    let token: String
    let client: String
    let inputs: [Object]

    init?(_ row: Object) {
        guard let id = row["id"] as? String else { return nil }
        token = id
        client = row["clientUserMessageId"] as? String ?? ""
        inputs = row["input"] as? [Object] ?? []
    }

    var text: String {
        inputs.compactMap { $0["text"] as? String }.joined(separator: "\n")
    }

    var hasImage: Bool {
        inputs.contains { ["image", "localImage"].contains($0["type"] as? String ?? "") }
    }

    func isUnchanged(in queue: [Self]) -> Bool {
        queue.contains { $0.token == token && $0.client == client && ($0.inputs as NSArray).isEqual(to: inputs) }
    }

    func confirmed(in items: [Object], after previous: Set<String>, allowText: Bool = false) -> Bool {
        items.contains { item in
            guard item["type"] as? String == "userMessage", let key = item["id"] as? String,
                  !previous.contains(key) else { return false }
            if let id = item["clientId"] as? String ?? item["clientUserMessageId"] as? String ?? item["client_id"] as? String {
                return !client.isEmpty && id == client
            }
            if !client.isEmpty && key == client { return true }
            guard allowText, !text.isEmpty, let content = item["content"] as? [Object] else { return false }
            return content.compactMap { $0["text"] as? String }.joined(separator: "\n") == text &&
                inputs.filter { ["image", "localImage"].contains($0["type"] as? String ?? "") }.count ==
                content.filter { ["image", "localImage", "local_image"].contains($0["type"] as? String ?? "") }.count
        }
    }

    func desktopSummary(active: Bool) -> Object {
        let visible = RemoteCodexContent.messageText(text).body
        return ["token":token, "text":RemoteCodexContent.clip(visible.isEmpty ? (hasImage ? "图片" : "附件") : visible, 2048),
                "canEdit":false,"canReorder":false,"canCancel":false,"canStart":false,
                "canSteer":active && (!text.isEmpty || hasImage)]
    }

    static func matches(_ content: [Object], text: String, files: [URL]) -> Bool {
        let body = content.compactMap { $0["text"] as? String }.joined(separator: "\n")
        let parsed = RemoteCodexContent.messageText(body)
        let images = content.filter { ["image","localImage","local_image","input_image"].contains($0["type"] as? String ?? "") }
        guard parsed.body == text, max(images.count, parsed.files.count) == files.count else { return false }
        if !parsed.files.isEmpty {
            let names = files.map(\.lastPathComponent)
            guard parsed.files.allSatisfy({ names.contains($0) || $0.hasPrefix("codex-clipboard-") }) else { return false }
        }
        return !text.isEmpty || !files.isEmpty
    }

    func position(in queue: [Self]) throws -> Int {
        let preview = DesktopQuestionControl.queuePreview(text)
        guard let index = queue.firstIndex(where: { $0.token == token && $0.client == client }),
              (queue[index].inputs as NSArray).isEqual(to: inputs),
              !queue.contains(where: { $0.token != token && DesktopQuestionControl.queuePreview($0.text) == preview }) else {
            throw RemoteCodexError.detail("待发消息已变化或有相同的预览，请先核对队列")
        }
        return index + 1
    }
}
