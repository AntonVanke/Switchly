import Foundation
import CryptoKit

extension RemoteCodexContent {
    struct Answer {
        let call: String
        let index: Int
        let question: String
        let text: String
    }

    struct Reply {
        let question: String
        let text: String
        let isOption: Bool
        var options: [String] = []
    }

    static let opening = "<send_user_message_question_reply>"
    static let closing = "</send_user_message_question_reply>"

    static func questionReplies(_ row: Object) -> [Answer]? {
        guard row["type"] as? String == "userMessage", let content = row["content"] as? [Object],
              content.allSatisfy({ $0["text"] is String }) else { return nil }
        let body = content.compactMap { $0["text"] as? String }.joined().trimmingCharacters(in: .whitespacesAndNewlines)
        guard body.hasPrefix(opening), body.hasSuffix(closing),
              let data = String(body.dropFirst(opening.count).dropLast(closing.count)).data(using: .utf8),
              let replies = (try? JSONSerialization.jsonObject(with: data)) as? [Object] else { return nil }
        let parsed = replies.compactMap { reply -> Answer? in
            guard let key = reply["questionItemId"] as? String,
                  let parts = (try? JSONSerialization.jsonObject(with: Data(key.utf8))) as? [Any],
                  parts.count == 3, parts[0] as? String == "request_user_input_async",
                  let id = parts[1] as? String, !id.isEmpty, let index = parts[2] as? Int, index >= 0,
                  let text = reply["answer"] as? String else { return nil }
            return Answer(call: id, index: index, question: clip(reply["question"]), text: clip(text, 32_000))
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

    static func transcript(_ raw: [Object], thread: String = "", resources: RemoteCodexResources? = nil,
                           directory: String = "") -> [Object] {
        var results: [Object] = []
        var positions = [String: Int]()
        for row in raw {
            let start = results.count
            if let replies = questionReplies(row) {
                var seen = Set<String>()
                for reply in replies where seen.insert(reply.call).inserted {
                    let call = reply.call
                    let group = replies.filter { $0.call == call }.sorted { $0.index < $1.index }
                    if positions[call] == nil {
                        positions[call] = results.count
                        let questions = group.map { ["id": String($0.index), "question": $0.question] }
                        results.append(["id": "reply-" + call, "replyTo": call, "kind": "question",
                                        "questions": questions, "text": "已回答"])
                    }
                    guard let index = positions[call] else { continue }
                    var answers = results[index]["answers"] as? [String: String] ?? [:]
                    for entry in group { answers[String(entry.index)] = entry.text }
                    results[index]["answers"] = answers
                    results[index]["answered"] = answers.keys.compactMap(Int.init).sorted()
                        .compactMap { answers[String($0)] }.joined(separator: "\n")
                    results[index]["text"] = "已回答"
                }
            } else {
                for item in item(row, thread: thread, resources: resources, directory: directory) {
                    if item["kind"] as? String == "question", let id = item["id"] as? String {
                        positions[id] = results.count
                    }
                    results.append(item)
                }
            }
            if let turn = row["desktopTurn"] as? String, !turn.isEmpty {
                for i in start..<results.count { results[i]["turnId"] = turn }
            }
        }
        return results
    }

    static func replies(questions: [Object], answers: [String: [String]]) throws -> [Reply] {
        guard !questions.isEmpty, questions.count == answers.count else {
            throw RemoteCodexError.detail("请回答所有问题")
        }
        return try questions.map { question in
            guard let key = question["id"] as? String, let title = question["question"] as? String,
                  let choices = answers[key], !choices.isEmpty, choices.count <= 2,
                  choices.allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.utf8.count <= 32_000 }) else {
                throw RemoteCodexError.detail("请回答所有问题")
            }
            let options = (question["options"] as? [Object] ?? []).compactMap { $0["label"] as? String }
            let option = options.contains(choices[0])
            guard choices.count == 1 || option else { throw RemoteCodexError.detail("请核对回答选项") }
            return Reply(question: title, text: choices.joined(separator: "\n"),
                         isOption: option && choices.count == 1, options: options)
        }
    }

    struct AnswerProof {
        let call: String
        private let expected: [SHA256.Digest]

        init(_ replies: [Reply], call: String) {
            self.call = call
            expected = replies.map { RemoteQueueEntry.digest($0.text) }
        }

        func received(in items: [Object]) -> Bool {
            var matched = Set<Int>()
            for item in items {
                guard let answers = questionReplies(item) else { continue }
                for answer in answers where answer.call == call {
                    guard expected.indices.contains(answer.index),
                          expected[answer.index] == RemoteQueueEntry.digest(answer.text) else { return false }
                    matched.insert(answer.index)
                }
            }
            return !expected.isEmpty && matched.count == expected.count
        }
    }

    static func received(_ replies: [Reply], call: String, in items: [Object]) -> Bool {
        AnswerProof(replies, call:call).received(in:items)
    }

    static func replyText(call: String, replies: [Reply]) throws -> String {
        var records: [[String: String]] = []
        for (index, reply) in replies.enumerated() {
            let data = try JSONSerialization.data(withJSONObject: ["request_user_input_async", call, index] as [Any])
            records.append(["questionItemId": String(decoding: data, as: UTF8.self), "question": reply.question,
                            "answer": reply.text])
        }
        let data = try JSONSerialization.data(withJSONObject: records, options: [.withoutEscapingSlashes, .sortedKeys])
        let json = String(decoding: data, as: UTF8.self).replacingOccurrences(of: "<", with: "\\u003c")
        return opening + "\n" + json + "\n" + closing
    }
}
