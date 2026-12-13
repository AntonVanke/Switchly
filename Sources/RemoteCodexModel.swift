import Foundation

enum RemoteModelOptions {
    typealias Object = [String: Any]
    private static let astra = "gpt-6.3-astra"
    private static let levels = ["max", "xhigh", "high", "medium", "low", "none"]

    static func catalog(_ entry: Object) -> Object? {
        guard let model = entry["model"] as? String, entry["hidden"] as? Bool != true else { return nil }
        let efforts = (entry["supportedReasoningEfforts"] as? [Object] ?? []).compactMap { $0["reasoningEffort"] as? String }
        let depths = efforts.filter { $0 != "disabled" && (model != astra || levels.contains($0)) }
        let tiers = (entry["serviceTiers"] as? [Object] ?? []).compactMap { $0["id"] as? String }
            + (entry["additionalSpeedTiers"] as? [String] ?? [])
        let speed = tiers.first { $0 == "priority" || $0 == "fast" }
        var result: Object = ["id": model, "name": entry["displayName"] as? String ?? model,
                              "depths": depths, "fast": speed != nil, "isDefault": entry["isDefault"] as? Bool ?? false]
        result["fastTier"] = speed
        if let depth = entry["defaultReasoningEffort"] as? String, depths.contains(depth) {
            result["defaultDepth"] = depth
        }
        return result
    }

    static func turn(_ params: Object, models: [String: Object], model: String?, depth: String?) throws -> Object {
        if params["mode"] as? String == "steer" { return [:] }
        let explicit = (params["model"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let plan = params["plan"] as? Bool == true
        let preferred = models.first { $0.value["isDefault"] as? Bool == true }?.key
        guard let id = explicit ?? model ?? preferred ?? (plan ? models.keys.sorted().first : nil) else {
            if plan { throw RemoteCodexError.detail("请选择模型") }
            return [:]
        }
        let supported = models[id]
        if explicit != nil && supported == nil { throw RemoteCodexError.detail("请刷新模型列表") }
        let available = supported?["depths"] as? [String] ?? (id == astra ? levels : [])
        let requested = params["depth"] as? String ?? (explicit == nil ? depth : nil)
        let defaultDepth = supported?["defaultDepth"] as? String
        var result: Object = ["model": id]
        if let requested, !requested.isEmpty, requested != "auto" {
            if requested == "disabled" {
                result["effort"] = available.contains("none") ? "none" : defaultDepth ?? available.first
            } else if id == astra && (requested == "persistent" || requested == "ultra") {
                // Some app-server builds translate these modes to reasoning.effort=disabled.
                result["effort"] = levels.first(where: available.contains)
            } else if available.contains(requested) {
                result["effort"] = requested
            } else if explicit != nil {
                throw RemoteCodexError.detail("模型不支持此思考深度")
            }
        }
        if id == astra && result["effort"] == nil {
            result["effort"] = defaultDepth ?? (available.contains("medium") ? "medium" : available.first)
        }
        if let fast = params["fast"] as? Bool, let tier = supported?["fastTier"] as? String {
            result["serviceTierForTurn"] = fast ? tier : "default"
        }
        if plan {
            let settings: Object = ["model": id, "reasoning_effort": result["effort"] ?? NSNull(),
                                    "developer_instructions": NSNull()]
            result["collaborationMode"] = ["mode": "plan", "settings": settings] as Object
        }
        return result
    }

    static func subscription(_ args: Object, options: Object) -> Object {
        var result = args
        result["model"] = options["model"] ?? args["model"]
        if let effort = options["effort"] as? String {
            // A restored queue can start before the first turn/start request.
            var config = args["config"] as? Object ?? [:]
            config["model_reasoning_effort"] = effort
            result["config"] = config
        }
        return result
    }
}
