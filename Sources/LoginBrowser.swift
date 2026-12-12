import AppKit

struct LoginBrowser: Identifiable, Hashable {
    let id: String
    let name: String
    let applicationURL: URL
    private static let webPage = URL(string: "https://example.com/")!

    @MainActor
    static func installed() -> [Self] {
        let workspace = NSWorkspace.shared
        var found: [String: Self] = [:]
        for url in workspace.urlsForApplications(toOpen: webPage) {
            guard let bundle = Bundle(url: url), let id = bundle.bundleIdentifier,
                  id != "com.openai.codex", id != "com.openai.chat", id != Bundle.main.bundleIdentifier,
                  found[id] == nil else { continue }
            let types = bundle.object(forInfoDictionaryKey: "CFBundleURLTypes") as? [[String: Any]] ?? []
            let schemes = Set(types.flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] }.map { $0.lowercased() })
            guard schemes.isSuperset(of: ["http", "https"]) else { continue }
            let name = bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
                ?? bundle.object(forInfoDictionaryKey: "CFBundleName") as? String
                ?? url.deletingPathExtension().lastPathComponent
            found[id] = Self(id: id, name: name, applicationURL: url)
        }
        return found.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    @MainActor
    static func systemDefault(in browsers: [Self]) -> Self? {
        guard let defaultURL = NSWorkspace.shared.urlForApplication(toOpen: webPage),
              let id = Bundle(url: defaultURL)?.bundleIdentifier else { return nil }
        return browsers.first { $0.id == id }
    }
}

enum LoginDestination: Hashable {
    case builtIn, systemDefault, browser(LoginBrowser), copyLink
}

@MainActor
struct LoginLinkServices {
    var browsers: @MainActor () -> [LoginBrowser] = LoginBrowser.installed
    var openInBrowser: @MainActor (URL, LoginBrowser) async -> Bool = { url, browser in
        let configuration = NSWorkspace.OpenConfiguration()
        do {
            _ = try await NSWorkspace.shared.open([url], withApplicationAt: browser.applicationURL, configuration: configuration)
            return true
        } catch { return false }
    }
    var copy: @MainActor (URL) -> Int? = { url in
        let board = NSPasteboard.general
        let item = NSPasteboardItem()
        guard item.setString(url.absoluteString, forType: .string),
              item.setData(Data(), forType: .init("org.nspasteboard.TransientType")),
              item.setData(Data(), forType: .init("org.nspasteboard.ConcealedType")) else { return nil }
        board.prepareForNewContents(with: .currentHostOnly)
        return board.writeObjects([item]) ? board.changeCount : nil
    }
    var clearCopy: @MainActor (Int) -> Void = { changeCount in
        let board = NSPasteboard.general
        if board.changeCount == changeCount { board.clearContents() }
    }
}
