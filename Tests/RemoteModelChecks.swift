import Foundation

@main
struct RemoteModelChecks {
    typealias Object = [String: Any]
    static func main() throws {
        let slug = "gpt-6.3-astra"
        let levels = ["low", "medium", "high", "xhigh", "max", "ultra", "persistent"]
        let model: Object = [
            "slug":slug, "visibility":"list", "display_name":"GPT-6.3-Astra",
            "supported_reasoning_levels":(levels + ["disabled"]).map { ["effort":$0] },
            "service_tiers":[["id":"priority"]]
        ]
        let row = RemoteModelOptions.catalog(model)!
        precondition(row["depths"] as? [String] == levels)
        precondition(RemoteModelOptions.catalog(["slug":"hidden","visibility":"hide"]) == nil)
        for level in levels {
            let choice = try RemoteModelOptions.Choice(["model":slug, "depth":level], models:[row])
            precondition(choice?.depth == level && choice?.fast == nil)
        }
        for level in ["disabled","unknown"] {
            do {
                _ = try RemoteModelOptions.Choice(["model":slug,"depth":level], models:[row])
                preconditionFailure("Invalid desktop depth")
            } catch RemoteCodexError.detail {}
        }
        let inherited = try RemoteModelOptions.Choice([:], models:[])
        precondition(inherited == nil)
    }
}
