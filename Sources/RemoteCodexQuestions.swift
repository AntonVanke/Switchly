import Foundation

extension RemoteCodexContent {
    struct Answer {
        let call: String
        let index: Int
        let text: String
    }

    static let opening = "<send_user_message_question_reply>"
    static let closing = "</send_user_message_question_reply>"

    static func questionReplies(_ row: Object) -> [Answer]? {
        guard row["type"] as? String == "userMessage", let content = row["content"] as? [Object],
              content.count == 1, let body = content.first?["text"] as? String,
              body.hasPrefix(opening), body.hasSuffix(closing),
              let data = String(body.dropFirst(opening.count).dropLast(closing.count)).data(using: .utf8),
              let replies = (try? JSONSerialization.jsonObject(with: data)) as? [Object] else { return nil }
        let parsed = replies.compactMap { reply -> Answer? in
            guard let key = reply["questionItemId"] as? String,
                  let parts = (try? JSONSerialization.jsonObject(with: Data(key.utf8))) as? [Any],
                  parts.count == 3, parts[0] as? String == "request_user_input_async",
                  let id = parts[1] as? String, let index = parts[2] as? Int,
                  let text = reply["answer"] as? String else { return nil }
            return Answer(call: id, index: index, text: text)
        }
        return parsed.isEmpty ? nil : parsed
    }

    static func questionItems(_ row: Object, id: String) -> [Object] {
        let list = row["questions"] as? [Object] ?? []
        let questions = list.enumerated().compactMap { index, input -> Object? in
            guard let title = input["title"] as? String, !title.isEmpty, input["isSecret"] as? Bool != true else { return nil }
            let options = (input["options"] as? [String] ?? []).map { ["label": clip($0)] }
            return ["id": String(index), "question": clip(title), "options": options]
        }
        var body = clip(row["text"], 256_000)
        guard !questions.isEmpty, questions.count == list.count else {
            return list.isEmpty && !body.isEmpty ? [["id": id, "kind": "assistant", "text": body]] : []
        }
        for q in list {
            let title = q["title"] as? String ?? ""
            let lines = (q["options"] as? [String] ?? []).map { "- " + $0 }
            let block = ([title] + lines).joined(separator: "\n")
            body = body.replacingOccurrences(of: block, with: "")
            if body.trimmingCharacters(in: .whitespacesAndNewlines) == lines.joined(separator: "\n") { body = "" }
        }
        var results: [Object] = []
        body = body.trimmingCharacters(in: .whitespacesAndNewlines)
        if !body.isEmpty { results.append(["id": id + ".body", "kind": "assistant", "text": body]) }
        results.append(["id": id, "kind": "question", "text": "等待回答", "questions": questions])
        return results
    }

    static func transcript(_ raw: [Object], thread: String = "", resources: RemoteCodexResources? = nil) -> [Object] {
        var results: [Object] = []
        var positions = [String: Int]()
        for row in raw {
            if let replies = questionReplies(row) {
                for (call, group) in Dictionary(grouping: replies, by: \.call) {
                    let text = group.sorted { $0.index < $1.index }.map(\.text).joined(separator: "\n")
                    if let index = positions[call] {
                        results[index]["answered"] = text
                    } else {
                        results.append(["id": "reply-" + call, "kind": "user", "text": text])
                    }
                }
            } else {
                for item in item(row, thread: thread, resources: resources) {
                    if item["kind"] as? String == "question", let id = item["id"] as? String {
                        positions[id] = results.count
                    }
                    results.append(item)
                }
            }
        }
        return results
    }

    static func replyText(call: String, questions: [Object], answers: [String: [String]]) throws -> String {
        var records: [[String: String]] = []
        for (index, question) in questions.enumerated() {
            guard let key = question["id"] as? String, let title = question["question"] as? String,
                  let choices = answers[key], !choices.isEmpty, choices.count <= 2,
                  choices.allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.utf8.count <= 32_000 }) else {
                throw RemoteCodexError.detail("请回答所有问题")
            }
            let data = try JSONSerialization.data(withJSONObject: ["request_user_input_async", call, index] as [Any])
            records.append(["questionItemId": String(decoding: data, as: UTF8.self), "question": title,
                            "answer": choices.joined(separator: "\n")])
        }
        let data = try JSONSerialization.data(withJSONObject: records, options: [.withoutEscapingSlashes, .sortedKeys])
        let json = String(decoding: data, as: UTF8.self).replacingOccurrences(of: "<", with: "\\u003c")
        return opening + "\n" + json + "\n" + closing
    }
}
