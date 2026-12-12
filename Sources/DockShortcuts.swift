import Foundation

enum DockShortcuts {
    static func repairInstalledLinks() {
        let app = Bundle.main.bundleURL.standardizedFileURL
        guard app.path == "/Applications/Switchly.app",
              Bundle.main.bundleIdentifier == "local.gpt20x.switcher",
              Bundle(url: app.appendingPathComponent("Contents/Helpers/Switchly.app"))?.bundleIdentifier
                == "local.gpt20x.account-browser" else { return }
        let dock = "com.apple.dock" as CFString
        for key in ["persistent-apps", "recent-apps"] {
            guard let original = CFPreferencesCopyAppValue(key as CFString, dock) as? [[String: Any]],
                  let updated = repaired(original, installed: app),
                  let latest = CFPreferencesCopyAppValue(key as CFString, dock),
                  CFEqual(original as CFArray, latest) else { continue }
            CFPreferencesSetAppValue(key as CFString, updated as CFArray, dock)
            CFPreferencesAppSynchronize(dock)
        }
    }

    static func repaired(_ entries: [[String: Any]], installed: URL) -> [[String: Any]]? {
        let legacy = installed.deletingLastPathComponent().appendingPathComponent("GPT20X.app", isDirectory: true)
        let helper = installed.appendingPathComponent("Contents/Helpers/Switchly.app", isDirectory: true)
        var result = entries
        var changed = false
        for index in result.indices {
            guard var tile = entries[index]["tile-data"] as? [String: Any],
                  var location = tile["file-data"] as? [String: Any],
                  let raw = location["_CFURLString"] as? String,
                  let old = URL(string: raw), old.isFileURL else { continue }
            let replacement: URL
            switch tile["bundle-identifier"] as? String {
            case "local.gpt20x.switcher":
                guard [legacy.path, installed.path].contains(old.standardizedFileURL.path) else { continue }
                replacement = installed
            case "local.gpt20x.account-browser":
                let roots = [legacy, installed].map { $0.appendingPathComponent("Contents/Helpers").path }
                guard roots.contains(old.standardizedFileURL.deletingLastPathComponent().path),
                      ["AccountBrowser.app", "Switchly.app"].contains(old.lastPathComponent) else { continue }
                replacement = helper
            default: continue
            }
            if old.standardizedFileURL.path == replacement.path, tile["file-label"] as? String == "Switchly" {
                guard let bookmark = tile["book"] as? Data else { continue }
                var stale = false
                let resolved = try? URL(resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting],
                                        relativeTo: nil, bookmarkDataIsStale: &stale)
                if resolved?.standardizedFileURL.path == replacement.path, !stale { continue }
            }
            guard let bookmark = try? replacement.bookmarkData() else { continue }
            location["_CFURLString"] = replacement.absoluteString
            location["_CFURLStringType"] = 15
            tile["book"] = bookmark
            tile["file-label"] = "Switchly"
            tile["file-data"] = location
            result[index]["tile-data"] = tile
            changed = true
        }
        return changed ? result : nil
    }
}
