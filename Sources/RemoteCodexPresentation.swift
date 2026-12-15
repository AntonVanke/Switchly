import Foundation

extension RemoteCodexContent {
    static func messageText(_ raw: String) -> (body: String, files: [String]) {
        var body = raw.replacingOccurrences(of: "\r\n", with: "\n")
        var names = [String]()
        if body.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("# Files mentioned by the user:") {
            let start = body.range(of: "\n## My request:")
            let header = body[..<(start?.lowerBound ?? body.endIndex)]
            for line in header.split(separator: "\n") where line.hasPrefix("## ") {
                if let end = line.range(of: ": /")?.lowerBound {
                    let name = String(line[..<end].dropFirst(3))
                    names.append(clip((name as NSString).lastPathComponent, 256))
                }
            }
            if let start {
                body = String(body[start.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                if body.contains("&#") {
                    let regex = try! NSRegularExpression(pattern: #"&#(x[0-9a-fA-F]{1,6}|[0-9]{1,7});"#)
                    for match in regex.matches(in: body, range: NSRange(body.startIndex..., in: body)).reversed() {
                        guard let range = Range(match.range, in: body), let digits = Range(match.range(at: 1), in: body) else { continue }
                        let value = body[digits]
                        let hex = value.hasPrefix("x")
                        if let number = UInt32(value.dropFirst(hex ? 1 : 0), radix: hex ? 16 : 10), let scalar = Unicode.Scalar(number) {
                            body.replaceSubrange(range, with: String(scalar))
                        }
                    }
                }
            } else if !names.isEmpty || body.contains("Image attachment: true") { body = "" }
        }
        if body.contains("/SwitchlyAttachments/") {
            let lines = body.components(separatedBy: "\n").filter { line in
                guard line.hasPrefix("附件路径 /"), let root = line.range(of: "/SwitchlyAttachments/") else { return true }
                let parts = line[root.upperBound...].split(separator: "/")
                guard parts.count == 2, UUID(uuidString: String(parts[0])) != nil else { return true }
                names.append(RemoteUpload.displayName(URL(fileURLWithPath:String(line.dropFirst("附件路径 ".count)))))
                return false
            }
            body = lines.joined(separator: "\n").trimmingCharacters(in: .newlines)
        }
        return (body, names)
    }

    static func userMessage(_ row: Object, id: String, thread: String, resources: RemoteCodexResources?) -> [Object] {
        var lines = [String](), names = [String](), attachments = [Object]()
        var position = 0
        for entry in row["content"] as? [Object] ?? [] {
            switch entry["type"] as? String {
            case "text":
                let message = messageText(clip(entry["text"], 128_000))
                if !message.body.isEmpty { lines.append(message.body) }
                names += message.files
            case "image", "localImage", "local_image", "input_image":
                let path = entry["path"] as? String ?? ""
                var attachment: Object = ["name": path.isEmpty ? "图片" : clip(RemoteUpload.displayName(URL(fileURLWithPath:path)), 256)]
                attachment["resource"] = resources?.image(entry, thread: thread, message: id, position: position)
                position += 1
                attachments.append(attachment)
            case "audio", "localAudio", "local_audio": attachments.append(["name": "音频"])
            case "mention", "skill": lines.append("@" + clip(entry["name"], 100))
            default: break
            }
        }
        for name in names where !name.isEmpty {
            if attachments.contains(where: { $0["name"] as? String == name }) { continue }
            if ["png","jpg","jpeg","webp","gif","heic","heif","tiff","bmp"].contains((name as NSString).pathExtension.lowercased()),
               let unnamed = attachments.firstIndex(where: { $0["name"] as? String == "图片" }) {
                attachments[unnamed]["name"] = name
            } else { attachments.append(["name": name]) }
        }
        let text = clip(lines.joined(separator: "\n"), 128_000)
        guard !text.isEmpty || !attachments.isEmpty else { return [] }
        var result: Object = ["id": id, "kind": "user", "text": text]
        result["clientMessageId"] = row["clientId"] as? String ?? row["clientUserMessageId"] as? String
        if !attachments.isEmpty { result["attachments"] = attachments }
        return [result]
    }

    private static let visualization = try! NSRegularExpression(pattern: "\u{e200}visualize\u{e202}([^\u{e201}]*)\u{e201}")
    private static let markdownFile = try! NSRegularExpression(
        pattern: #"\x60+[^\x60\n]*\x60+|(!?)\[[^\[\]\n]*\]\(((?:[^()\n]|\([^()\n]*\))+)\)"#)
    private static let fence = try! NSRegularExpression(pattern: #"(?m)^ {0,3}(\x60{3,}|~{3,})([^\n]*)\n([\s\S]*?)(?:^ {0,3}\1[ \t]*$|\z)"#)

    static func assistant(_ row: Object, thread: String, resources: RemoteCodexResources, directory: String = "",
                          streaming: Bool = false) -> Object {
        var result = row
        if streaming { result["streaming"] = true }
        guard var text = row["text"] as? String else { return row }
        if text.contains("\u{e200}") {
            if let start = text.lastIndex(of: "\u{e200}"), !text[start...].contains("\u{e201}") {
                text.removeSubrange(start...)
            }
            for match in visualization.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed() {
                guard let range = Range(match.range, in: text), let json = Range(match.range(at: 1), in: text) else { continue }
                let data = Data(text[json].utf8)
                var label = "预览已不可用"
                if let info = try? JSONSerialization.jsonObject(with: data) as? Object,
                   let path = info["path"] as? String, let key = resources.preview(path, thread: thread) {
                    label = "[打开预览](switchly-preview:\(key))"
                }
                text.replaceSubrange(range, with: label)
            }
        }
        if text.contains("](") {
            var names = [String:String]()
            let range = NSRange(text.startIndex...,in:text)
            let examples = fence.matches(in:text,range:range).map(\.range)
            for match in markdownFile.matches(in:text,range:range).reversed() {
                guard let path = Range(match.range(at:2),in:text),
                      !examples.contains(where:{ NSLocationInRange(match.range.location,$0) }) else { continue }
                let inline = match.range(at:1).length == 1
                let raw = String(text[path])
                if let key = resources.replyImage(raw, thread:thread, directory:directory, inline:inline) {
                    names[key] = resources.filename(key)
                    text.replaceSubrange(path,with:(inline ? "switchly-image:" : "switchly-file:") + key)
                }
            }
            if !names.isEmpty { result["imageNames"] = names }
        }
        if text.contains("```") || text.contains("~~~") {
            var blocks = [String: Object]()
            for match in fence.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed() {
                guard let range = Range(match.range, in: text), let lang = Range(match.range(at: 2), in: text),
                      let code = Range(match.range(at: 3), in: text) else { continue }
                let content = text[code]
                let lines = content.split(separator: "\n", omittingEmptySubsequences: false)
                guard lines.count > 7 || content.utf8.count > 480 else { continue }
                let summary = clip(lines.prefix(4).joined(separator: "\n"), 320)
                var label = String(text[lang]).trimmingCharacters(in: .whitespaces)
                if !streaming || code.upperBound < range.upperBound {
                    let value = String(content)
                    let key = resources.detail(value, thread: thread)
                    blocks[key] = ["language": clip(label, 40), "lines": lines.count - (content.hasSuffix("\n") ? 1 : 0)]
                    label = "switchly-" + key
                }
                text.replaceSubrange(range, with: "```\(label)\n\(summary)\n```")
            }
            if !blocks.isEmpty { result["blocks"] = blocks }
        }
        result["text"] = text
        return result
    }
}
