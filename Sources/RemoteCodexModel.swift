import Foundation

enum RemoteModelOptions {
    typealias Object = [String: Any]
    static let levels: [String:[String]] = [
        "none":["关闭","关闭推理","None"], "minimal":["最低","Minimal"], "low":["低","Low"],
        "medium":["中","中等","标准","Medium","Standard"], "high":["高","High"],
        "xhigh":["极高","極高","超高","Extra high","XHigh"], "max":["最大","Max","Maximum"],
        "ultra":["Ultra"], "persistent":["持续","持續","Persistent"]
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

    struct Choice {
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
