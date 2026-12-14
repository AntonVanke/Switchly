import Foundation
import SQLite3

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
        for suffix in ["∞", "持续", "Persistent mode"] {
            let selection = RemoteModelOptions.selection("GPT-6.3 Astra " + suffix, models:[row])
            precondition(selection?["depth"] as? String == "persistent")
        }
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
        try recent(row)
    }

    private static func recent(_ row: Object) throws {
        let physical = realpath(FileManager.default.temporaryDirectory.path, nil)!
        defer { free(physical) }
        let home = URL(fileURLWithPath: String(cString: physical)).appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: home) }
        var db: OpaquePointer?
        precondition(sqlite3_open(home.appendingPathComponent(DesktopIndex.settings).path, &db) == SQLITE_OK)
        defer { sqlite3_close(db) }
        func execute(_ sql: String) { precondition(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK) }
        func selected() -> Object? { RemoteModelOptions.recent(home: home, models: [row]) }
        let key = "composer-recent-model-configurations-v1"
        let active = "electron-owner-atoms:current"
        let thread = UUID().uuidString.lowercased()
        execute("""
            CREATE TABLE settings(scope,key,value);
            INSERT INTO settings VALUES('electron-owner-atoms:previous','\(key)','[{"model":"gpt-6.3-astra","reasoningEffort":"max"}]');
            INSERT INTO settings VALUES('\(active)','\(key)','[{"model":"gpt-6.3-astra","reasoningEffort":"persistent","serviceTier":"priority"}]');
            INSERT INTO settings VALUES('\(active)','desktop-last-route-v1','{"route":"/local/\(thread)?hostId=local"}');
            """)
        precondition(selected() == nil && DesktopProjects.selected(home: home) == nil)
        execute("INSERT INTO settings VALUES('global','electron-renderer-content-owner','\"current\"')")
        precondition(DesktopProjects.ownerScope(home: home) == active && DesktopProjects.selected(home: home) == thread)
        let recent = selected()
        precondition(recent?["source"] as? String == "recent" && recent?["model"] as? String == "gpt-6.3-astra")
        precondition(recent?["depth"] as? String == "persistent" && recent?["fast"] as? Bool == true)
        execute("""
            UPDATE settings SET value='[{"model":"gpt-6.3-astra","reasoningEffort":"disabled","serviceTier":"unknown"}]'
            WHERE scope='\(active)' AND key='\(key)'
            """)
        let outdated = selected()
        precondition(outdated?["depth"] == nil && outdated?["fast"] == nil)
        execute("""
            UPDATE settings SET value='[{"model":"retired"},{"model":"gpt-6.3-astra","reasoningEffort":"max"}]'
            WHERE scope='\(active)' AND key='\(key)'
            """)
        precondition(selected() == nil)
        execute("UPDATE settings SET value='\"unseen\"' WHERE scope='global'")
        precondition(selected() == nil && DesktopProjects.selected(home: home) == nil)
        print("Recent desktop model checks passed: owner isolation, route, persistent mode and obsolete options")
    }
}
