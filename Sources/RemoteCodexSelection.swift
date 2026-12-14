import Foundation

extension RemoteModelOptions {
    // The recent list belongs to the signed-in desktop renderer. It describes a
    // previous choice, never an instruction to change the next composer.
    static func recent(home: URL, models: [Object]) -> Object? {
        guard let scope = DesktopProjects.ownerScope(home: home),
              let json = DesktopIndex(home: home).rows(DesktopIndex.settings, """
              SELECT value FROM settings WHERE scope=? AND key='composer-recent-model-configurations-v1'
              """, scope).first?.first,
              let entries = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [Object],
              let entry = entries.first, let id = entry["model"] as? String,
              let row = models.first(where: { $0["id"] as? String == id }) else { return nil }
        var selection: Object = ["model":id, "source":"recent"]
        if let depth = entry["reasoningEffort"] as? String, (row["depths"] as? [String])?.contains(depth) == true {
            selection["depth"] = depth
        }
        if row["fast"] as? Bool == true, let tier = entry["serviceTier"] as? String,
           ["priority","fast","default","standard"].contains(tier) {
            selection["fast"] = tier == "priority" || tier == "fast"
        }
        return selection
    }
}
