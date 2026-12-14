import Foundation

enum RemoteModelOptions {
    typealias Object = [String: Any]
    static let levels: [String:[String]] = [
        "none":["关闭","关闭推理","None"], "minimal":["最低","Minimal"], "low":["低","Low"],
        "medium":["中","中等","标准","Medium","Standard"], "high":["高","High"],
        "xhigh":["极高","極高","超高","Extra high","XHigh"], "max":["最大","Max","Maximum"],
        "ultra":["Ultra"], "persistent":["持续","持續","持续模式","持續模式","Persistent","Persistent mode","∞"]
    ]

    static func catalog(_ entry: Object) -> Object? {
        guard entry["visibility"] as? String == "list", let model = entry["slug"] as? String else { return nil }
        let depths = (entry["supported_reasoning_levels"] as? [Object] ?? [])
            .compactMap { $0["effort"] as? String }.filter { levels[$0] != nil }
        let tiers = (entry["service_tiers"] as? [Object] ?? []).compactMap { $0["id"] as? String }
        return ["id":model, "name":entry["display_name"] as? String ?? model, "depths":depths,
                "fast":tiers.contains("priority") || tiers.contains("fast")]
    }

    static func models(home: URL) -> [Object] {
        let url = home.appendingPathComponent("models_cache.json")
        guard let bytes = try? Data(contentsOf: url), let cache = try? JSONSerialization.jsonObject(with: bytes) as? Object,
              let entries = cache["models"] as? [Object] else { return [] }
        return entries.compactMap(catalog)
    }

    static func compact(_ text: String) -> String {
        text.lowercased().filter { !$0.isWhitespace && !"-‑·".contains($0) }
    }

    // Desktop uses spaces in some names where the model catalog uses hyphens.
    // Match the entire remaining label so GPT-6 cannot match GPT-6.3.
    static func selection(_ title: String, models: [Object]) -> Object? {
        let text = compact(title)
        let choices = models.compactMap { row -> Object? in
            guard let model = row["id"] as? String, let name = row["name"] as? String else { return nil }
            let prefixes = [compact(name), compact(model)].filter { !$0.isEmpty && text.hasPrefix($0) }
            guard let prefix = prefixes.max(by: { $0.count < $1.count }) else { return nil }
            var suffix = String(text.dropFirst(prefix.count))
            var result: Object = ["model":model]
            for (tier, fast) in [("快速模式",true),("快速",true),("fastmode",true),("fast",true),
                                 ("⚡",true),("标准模式",false),("standardmode",false)] where suffix.hasSuffix(tier) {
                suffix.removeLast(tier.count)
                result["fast"] = fast
                break
            }
            if !suffix.isEmpty {
                guard let level = levels.first(where: { $0.value.contains { compact($0) == suffix } }) else { return nil }
                result["depth"] = level.key
            }
            return result
        }
        return choices.count == 1 ? choices.first : nil
    }

    struct Choice {
        let id: String
        let name: String
        let depth: String?
        let fast: Bool?

        init?(_ params: Object, models: [Object]) throws {
            guard let model = params["model"] as? String, !model.isEmpty else {
                if params["depth"] != nil { throw RemoteCodexError.detail("请重新选择模型和思考深度") }
                return nil
            }
            guard let row = models.first(where: { $0["id"] as? String == model }),
                  let label = row["name"] as? String else { throw RemoteCodexError.detail("请核对 Mac 可用模型") }
            id = model
            name = label
            let requested = params["depth"] as? String
            depth = requested == "auto" ? nil : requested
            if let depth, (row["depths"] as? [String])?.contains(depth) != true {
                throw RemoteCodexError.detail("Mac 未提供此思考深度，请重新选择")
            }
            fast = params["fast"] as? Bool
        }
    }
}
