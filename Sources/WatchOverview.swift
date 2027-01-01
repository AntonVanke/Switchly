import Foundation

enum WatchOverview {
    typealias Object = [String: Any]

    // Read-only account data. Account actions always require a separate phone confirmation.
    static func authorize(_ request: Object) throws {
        let args = request["params"] as? Object ?? [:]
        switch request["method"] as? String {
        case "watch.overview", "watch.handoff", "device", "unlink", "answer", "continueTask": return
        case "send", "enqueue":
            let mode = request["method"] as? String == "enqueue" ? "follow" : "steer"
            if args["threadId"] is String, args["expectedTurnId"] is String,
               args["mode"] as? String == mode, args["uploads"] == nil { return }
        default: break
        }
        throw RemoteFailure.message("请在手机或 Mac 上执行此操作")
    }

    static func accounts(_ rows: [Object]) -> [Object] {
        rows.map { item in
            var result = item.filter { ["id","name","plan","current","authorized","authorizationExpired","recommended","quotas"].contains($0.key) }
            if let name = item["name"] as? String, let at = name.firstIndex(of: "@") {
                result["name"] = String(name[..<at])
            }
            return result
        }
    }

    static func speed(_ reading: GenerationSpeed) -> Object {
        guard let model = reading.mostRecent else { return [:] }
        let rates: [Any] = model.hours.map { hour in
            if let rate = hour.rate { return rate }
            return NSNull()
        }
        var result: Object = ["model":model.id, "samples":rates, "lastAt":model.lastAt]
        result["current"] = model.latest
        result["average"] = model.day.rate
        result["baseline"] = model.baseline
        return result
    }

    static func task(_ rows: [Object], selected: String?) -> String? {
        if let selected, rows.contains(where: { $0["id"] as? String == selected }) { return selected }
        for states in [["waiting","approval"], ["running","thinking","reconnecting"]] {
            if let row = rows.first(where: { states.contains($0["state"] as? String ?? "") }) {
                return row["id"] as? String
            }
        }
        return rows.first?["id"] as? String
    }

    static func history(_ source: Object) -> Object {
        let fields = ["state","turnId","lastTurnId","startedAt","durationMs","model","modelBusy","accountBlocked",
                      "blockedReason","canQueue","canSteer","steerTurnId","resumeTurnId","sendReceipts","answerReceipts"]
        var result = source.filter { fields.contains($0.key) }
        let rows = source["items"] as? [Object] ?? []
        let turn = source["lastTurnId"] as? String
        var items = [Object]()
        var count = 0
        var remaining = 128 << 10
        for row in rows.reversed() {
            if let turn, let itemTurn = row["turnId"] as? String, turn != itemTurn { continue }
            switch row["kind"] as? String {
            case "question" where row["requestId"] != nil && row["answered"] == nil:
                let prompt = row.filter { ["id","kind","turnId","requestId","questions","text"].contains($0.key) }
                if let data = try? JSONSerialization.data(withJSONObject: prompt), data.count <= remaining {
                    remaining -= data.count
                    items.append(prompt)
                } else { result["blockedReason"] = "问题较长，请在手机上回答" }
            case "activity", "error":
                guard count < 3 else { continue }
                count += 1
                var summary = row.filter { ["id","kind","turnId","category"].contains($0.key) }
                for key in ["title","text"] {
                    if let value = row[key] as? String { summary[key] = String(value.prefix(150)) }
                }
                items.append(summary)
            default: break
            }
        }
        if source["watchApproval"] as? Bool == true {
            result["state"] = "approval"
            result["canQueue"] = false
            result["canSteer"] = false
            items.insert(["kind":"approval","text":"请在 Mac 上审批"], at: 0)
        }
        result["items"] = Array(items.reversed())
        return result
    }
}
