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

    func confirmed(in items: [Object], after previous: Set<String>, allowText: Bool = false) -> Bool {
        items.contains { item in
            guard item["type"] as? String == "userMessage", let key = item["id"] as? String,
                  !previous.contains(key) else { return false }
            if let id = item["clientId"] as? String ?? item["clientUserMessageId"] as? String { return id == client }
            if key == client { return true }
            guard allowText, !text.isEmpty, let content = item["content"] as? [Object] else { return false }
            return content.compactMap { $0["text"] as? String }.joined(separator: "\n") == text &&
                hasImage == content.contains { ["image", "localImage", "local_image"].contains($0["type"] as? String ?? "") }
        }
    }

    var editable: String? {
        guard let first = inputs.first, first["type"] as? String == "text",
              let text = first["text"] as? String, !text.hasPrefix("\n"), text.utf8.count <= 128_000,
              (first["text_elements"] as? [Object] ?? []).isEmpty else { return nil }
        return text
    }

    func summary(steer: Bool, reorder: Bool) -> Object {
        let label = editable ?? (hasImage ? "图片" : "附件")
        return ["token":token, "text":label, "canEdit":editable != nil, "canSteer":steer, "canReorder":reorder]
    }

    func editing(_ params: Object) throws -> [Object] {
        guard let editable, params["expectedText"] as? String == editable,
              let text = (params["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty, text.utf8.count <= 128_000 else {
            throw RemoteCodexError.detail("待发消息已更改，请重新编辑")
        }
        var result = inputs
        result[0]["text"] = text
        return result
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
