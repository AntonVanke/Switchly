import CryptoKit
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

    var previewText: String {
        let visible = RemoteCodexContent.messageText(text)
        if visible.body.isEmpty && !hasImage { return visible.files.joined(separator:" ") }
        return visible.body
    }

    private static func image(_ input: Object) -> Bool {
        ["image","localImage","local_image","input_image"].contains(input["type"] as? String ?? "")
    }

    var hasImage: Bool { inputs.contains(where:Self.image) }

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
            return Self.digest(content.compactMap { $0["text"] as? String }.joined(separator: "\n")) == Self.digest(text) &&
                inputs.filter(Self.image).count == content.filter(Self.image).count
        }
    }

    func desktopSummary(active: Bool) -> Object {
        let visible = previewText
        return ["token":token, "text":RemoteCodexContent.clip(visible.isEmpty ? (hasImage ? "图片" : "附件") : visible, 2048),
                "canEdit":false,"canReorder":false,"canCancel":false,"canStart":false,
                "canSteer":active && (!text.isEmpty || hasImage)]
    }

    static func matches(_ content: [Object], text: String, files: [URL]) -> Bool {
        matches(content, digest: digest(text), files:files)
    }

    static func digest(_ text: String) -> SHA256.Digest {
        // The desktop editor can append a paragraph break even to a one-line draft.
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        return SHA256.hash(data: Data(body.precomposedStringWithCanonicalMapping.utf8))
    }

    static func matches(_ content: [Object], digest expected: SHA256.Digest, files: [URL]) -> Bool {
        let body = content.compactMap { $0["text"] as? String }.joined(separator: "\n")
        let parsed = RemoteCodexContent.messageText(body)
        let images = content.filter(image)
        guard digest(parsed.body) == expected, !parsed.body.isEmpty || !files.isEmpty,
              images.count <= files.filter(RemoteUpload.isImage).count else { return false }
        // A receipt may contain a staged name, the original name, or a separate
        // image entry. Consume each named attachment once, including duplicates.
        var remaining = files
        for name in parsed.files {
            let index = remaining.firstIndex { $0.lastPathComponent == name || RemoteUpload.displayName($0) == name }
            if let index {
                remaining.remove(at:index)
            } else if name.hasPrefix("codex-clipboard-"), let image = remaining.firstIndex(where:RemoteUpload.isImage) {
                remaining.remove(at:image)
            } else { return false }
        }
        return remaining.count <= images.count && remaining.allSatisfy(RemoteUpload.isImage)
    }

    func position(in queue: [Self]) throws -> Int {
        let preview = DesktopQuestionControl.queuePreview(previewText)
        guard let index = queue.firstIndex(where: { $0.token == token && $0.client == client }),
              (queue[index].inputs as NSArray).isEqual(to: inputs),
              !queue.contains(where: { $0.token != token && DesktopQuestionControl.queuePreview($0.previewText) == preview }) else {
            throw RemoteCodexError.detail("待发消息已变化或有相同的预览，请先核对队列")
        }
        return index + 1
    }
}
