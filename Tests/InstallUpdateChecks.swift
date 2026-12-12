import Foundation

func runInstallUpdateChecks() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("switchly-update-check-" + UUID().uuidString)
    let target = root.appendingPathComponent("Switchly.app")
    let legacy = root.appendingPathComponent("GPT20X.app")
    defer { try? fm.removeItem(at: root) }

    func bundle(_ url: URL, _ version: String) throws {
        let contents = url.appendingPathComponent("Contents")
        try fm.createDirectory(at: contents.appendingPathComponent("Resources"), withIntermediateDirectories: true)
        let values = ["CFBundleIdentifier": identifier, "CFBundleName": "Fixture", "CFBundleVersion": version,
                      "CFBundleShortVersionString": version, "CFBundlePackageType": "APPL", "CFBundleExecutable": "Switchly"]
        let plist = try PropertyListSerialization.data(fromPropertyList: values, format: .xml, options: 0)
        try plist.write(to: contents.appendingPathComponent("Info.plist"))
        try Data(version.utf8).write(to: contents.appendingPathComponent("Resources/payload"))
    }

    func stage(_ version: String) throws -> PendingUpdate {
        let update = PendingUpdate(stage: root.appendingPathComponent(UUID().uuidString), target: target, legacy: legacy,
                                   oldTarget: inode(target), oldLegacy: inode(legacy))
        try bundle(update.staged, version)
        try withInstallLock(in: root) { try update.publish() }
        return update
    }

    func sleeper() throws -> Process {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sleep")
        p.arguments = ["60"]
        try p.run()
        return p
    }

    func check(_ ok: Bool, _ message: String) throws {
        if !ok { throw NSError(domain: "Switchly.UpdateChecks", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
    }

    func signedFixture(_ version: String) throws -> URL {
        let app = root.appendingPathComponent(version + "/Switchly.app")
        try bundle(app, version)
        let binaries = app.appendingPathComponent("Contents/MacOS")
        try fm.createDirectory(at: binaries, withIntermediateDirectories: false)
        try fm.copyItem(at: URL(fileURLWithPath: CommandLine.arguments[0]), to: binaries.appendingPathComponent("Switchly"))
        try run(URL(fileURLWithPath: "/usr/bin/codesign"), ["--force", "--sign", "-", "--identifier", identifier, app.path])
        return app
    }

    let installed = try signedFixture("0.19.9")
    let upgrade = try signedFixture("0.19.10")
    try validateRelease(upgrade, replacing: installed, expectedVersion: "0.19.10")
    func reject(_ candidate: URL, replacing current: URL, version: String) throws {
        do {
            try validateRelease(candidate, replacing: current, expectedVersion: version)
            try check(false, "Invalid release accepted")
        } catch InstallError.invalidBundle {}
    }
    try reject(upgrade, replacing: installed, version: "0.19.11")
    try reject(upgrade, replacing: upgrade, version: "0.19.10")
    try reject(installed, replacing: upgrade, version: "0.19.9")
    try Data("changed".utf8).write(to: upgrade.appendingPathComponent("Contents/Resources/payload"))
    try reject(upgrade, replacing: installed, version: "0.19.10")
    do {
        try run(URL(fileURLWithPath: "/usr/bin/true"), [], watcher: true)
        try check(false, "Require a watcher acknowledgement before quitting")
    } catch InstallError.watcherUnavailable {}

    try bundle(target, "1")
    let before = inode(target)!
    let main = try sleeper()
    defer { if main.isRunning { main.terminate(); main.waitUntilExit() } }
    let window = try sleeper()
    defer { if window.isRunning { window.terminate(); window.waitUntilExit() } }
    var opens = 0
    func advance(_ update: PendingUpdate) throws -> Bool {
        try withInstallLock(in: root) {
            try update.finishIfReady({ !main.isRunning && !window.isRunning }, launch: { _ in opens += 1 })
        }
    }

    let first = try stage("2")
    try check(!(try advance(first)) && inode(target) == before, "A live copy must retain its installed inode")
    let latest = try stage("3")
    try check(try advance(first) && inode(target) == before && opens == 0, "A superseded watcher must not activate")
    first.cleanStage(afterSuccess: true)
    main.terminate()
    main.waitUntilExit()
    try check(!(try advance(latest)) && inode(target) == before && opens == 0, "Wait for the helper as well")
    window.terminate()
    window.waitUntilExit()
    let expected = inode(latest.staged)!
    try check(try advance(latest) && inode(target) == expected && opens == 1, "Activate the latest staged bundle once")
    try check(try advance(latest) && opens == 1, "An already consumed update must not reopen")
    latest.cleanStage(afterSuccess: true)

    enum LaunchFailure: Error { case simulated }
    let invalid = try stage("4")
    do {
        _ = try invalid.finishIfReady({ true }, launch: { _ in throw LaunchFailure.simulated })
        try check(false, "Expected a launch failure")
    } catch LaunchFailure.simulated {}
    try check(inode(target) == expected && !invalid.isLatest(), "Restore the installed version after launch failure")
    invalid.cleanStage(afterSuccess: false)

    let external = try stage("5")
    try fm.moveItem(at: target, to: root.appendingPathComponent("prior.app"))
    try bundle(target, "external")
    let externalID = inode(target)!
    try check(try advance(external) && inode(target) == externalID && opens == 1, "Keep an external replacement")
    external.cleanStage(afterSuccess: true)

    try fm.moveItem(at: target, to: legacy)
    let migration = try stage("6")
    do {
        _ = try migration.finishIfReady({ true }, launch: { _ in throw LaunchFailure.simulated })
        try check(false, "Expected a migrated launch to fail")
    } catch LaunchFailure.simulated {}
    try check(inode(legacy) == externalID && inode(target) == nil, "Restore the legacy name on failure")
    migration.cleanStage(afterSuccess: false)

    let final = try stage("7")
    try check(try advance(final) && inode(legacy) == nil && inode(target) != nil && opens == 2, "Migrate a legacy installation")
    final.cleanStage(afterSuccess: true)
    let helper = target.appendingPathComponent("Contents/Helpers/Switchly.app", isDirectory: true)
    try fm.createDirectory(at: helper, withIntermediateDirectories: true)
    let oldHelper = legacy.appendingPathComponent("Contents/Helpers/AccountBrowser.app")
    func tile(_ label: String, _ id: String, _ file: URL) -> [String: Any] {
        ["GUID": 42, "tile-data": ["file-label": label, "bundle-identifier": id,
                                    "file-data": ["_CFURLString": file.absoluteString]]]
    }
    let unrelated = tile("Another app", "org.example", helper)
    let entries = [unrelated, tile("GPT20X", identifier, legacy),
                   tile("AccountBrowser", "local.gpt20x.account-browser", oldHelper)]
    guard let migrated = DockShortcuts.repaired(entries, installed: target) else {
        throw NSError(domain: "Switchly.DockMigration", code: 1)
    }
    try check(NSDictionary(dictionary: migrated[0]).isEqual(to: unrelated), "Keep unrelated Dock entries untouched")
    for (entry, expected) in zip(migrated.dropFirst(), [target, helper]) {
        let data = entry["tile-data"] as? [String: Any]
        let link = data?["file-data"] as? [String: Any]
        var stale = false
        let bookmark = try URL(resolvingBookmarkData: data?["book"] as? Data ?? Data(), options: [.withoutUI],
                               relativeTo: nil, bookmarkDataIsStale: &stale)
        try check(entry["GUID"] as? Int == 42 && data?["file-label"] as? String == "Switchly" &&
                  URL(string: link?["_CFURLString"] as? String ?? "")?.path == expected.path &&
                  bookmark.standardizedFileURL.path == expected.standardizedFileURL.path && !stale,
                  "Migrate both the Dock URL and bookmark while retaining its pin")
    }
    try check(DockShortcuts.repaired(migrated, installed: target) == nil, "Current Dock links need no update")
    print("Installer checks passed: live executable and window retention, latest update, activation, rollback, migration and Dock links.")
}
