import Foundation

@main
struct RemoteModelChecks {
    typealias Object = [String: Any]
    static func main() throws {
        let model = "gpt-6.3-astra"
        let levels = ["low", "medium", "high", "xhigh", "max"]
        func entry(_ id: String, _ depths: [String]) -> Object {
            RemoteModelOptions.catalog([
                "model": id, "isDefault": true, "defaultReasoningEffort": "medium",
                "supportedReasoningEfforts": depths.map { ["reasoningEffort": $0] },
                "serviceTiers": [["id": "priority"]]
            ])!
        }
        let advertised = levels + ["ultra", "persistent", "disabled"]
        let mapped = entry(model, advertised)
        precondition(mapped["depths"] as? [String] == levels)
        let catalog = [model: mapped]
        let automatic = try RemoteModelOptions.turn([:], models: catalog, model: nil, depth: nil)
        precondition(automatic["effort"] as? String == "medium")
        for (raw, target) in [("persistent", "max"), ("ultra", "max"), ("disabled", "medium"), ("xhigh", "xhigh")] {
            let params: Object = ["model": model, "depth": raw, "fast": true, "plan": true]
            let explicit = try RemoteModelOptions.turn(params, models: catalog, model: nil, depth: nil)
            let inherited = try RemoteModelOptions.turn([:], models: catalog, model: model, depth: raw)
            precondition(explicit["effort"] as? String == target && inherited["effort"] as? String == target)
            precondition(explicit["serviceTierForTurn"] as? String == "priority")
            let mode = explicit["collaborationMode"] as! Object
            let settings = mode["settings"] as! Object
            precondition(settings["reasoning_effort"] as? String == target)
            let resume = RemoteModelOptions.subscription(["threadId": "abc", "config": ["thread_unload_delay_secs": 0]],
                                                        options: inherited)
            let config = resume["config"] as! Object
            precondition(config["model_reasoning_effort"] as? String == target)
            precondition(config["thread_unload_delay_secs"] as? Int == 0)
            precondition(!String(describing: resume).contains("disabled"))
        }
        let short = [model: entry(model, ["none", "medium", "xhigh", "persistent"])]
        let fallback = try RemoteModelOptions.turn([:], models: short, model: model, depth: "persistent")
        precondition(fallback["effort"] as? String == "xhigh")
        let off = try RemoteModelOptions.turn([:], models: short, model: model, depth: "disabled")
        precondition(off["effort"] as? String == "none")
        let steer = try RemoteModelOptions.turn(["mode": "steer"], models: catalog, model: model, depth: "persistent")
        precondition(steer.isEmpty)
        let other = try RemoteModelOptions.turn([:], models: ["other": entry("other", advertised)], model: "other", depth: "ultra")
        precondition(other["effort"] as? String == "ultra")
        do {
            _ = try RemoteModelOptions.turn(["model": model, "depth": "bogus"], models: catalog, model: nil, depth: nil)
            preconditionFailure("Unknown depths must not reach the model")
        } catch RemoteCodexError.detail {}
        print("Remote model selection, plan, speed and queue settings passed")
    }
}
