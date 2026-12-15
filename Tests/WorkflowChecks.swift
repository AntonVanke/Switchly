import Foundation
import SQLite3

private struct CheckFailure: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

private func check(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
    if try !condition() { throw CheckFailure(message) }
}

@MainActor private final class BrowserFixture {
    var opens = 0
    var grantsConsent = true
}

@MainActor private final class ExportOwnerFixture {
    var approve = true
    var waits = false
    var count = 0
    var pending: CheckedContinuation<Bool, Never>?

    func verify() async throws {
        count += 1
        let approved = waits ? await withCheckedContinuation { pending = $0 } : approve
        if !approved { throw BackupOwnerAuthentication.Failure.cancelled }
    }
}

@MainActor private final class FixtureDesktop: DesktopSwitchLifecycle {
    let bundle: URL
    var process: DesktopProcess?
    var nextPID: pid_t = 1000
    var launches = 0
    var quits = 0
    var failNextLaunch = false
    var onQuit: (() throws -> Void)?
    var onLaunch: (() throws -> Void)?
    init(bundle: URL) {
        self.bundle = bundle
        self.process = DesktopProcess(pid: 999, launched: Date())
    }
    func application() throws -> URL { bundle }
    func running(at bundle: URL) throws -> DesktopProcess? { process }
    func quit(_ value: DesktopProcess, at bundle: URL) async throws {
        guard value == process else { throw CheckFailure("unexpected process") }
        quits += 1
        try onQuit?()
        process = nil
    }
    func launch(at bundle: URL) async throws -> DesktopProcess {
        if failNextLaunch {
            failNextLaunch = false
            throw CheckFailure("simulated launch failure")
        }
        nextPID += 1
        launches += 1
        try onLaunch?()
        let new = DesktopProcess(pid: nextPID, launched: Date())
        process = new
        return new
    }
}

@MainActor private final class FixtureTask {
    let thread = UUID().uuidString.lowercased()
    let turn = UUID().uuidString.lowercased()
    let home: URL
    var links = [URL]()
    var rollout: URL { home.appendingPathComponent("sessions/rollout-test-\(thread)_\(turn).jsonl") }

    init(home: URL) { self.home = home }

    func prepare(source: CodexAccountSnapshot) throws {
        try FileManager.default.createDirectory(at: rollout.deletingLastPathComponent(), withIntermediateDirectories: true)
        let owner = DesktopTaskContinuation.ownerKey(source)!
        try execute("state_5.sqlite", """
            CREATE TABLE threads(id TEXT, rollout_path TEXT, originator TEXT, thread_source TEXT, archived INTEGER);
            INSERT INTO threads VALUES ('\(thread)', '\(rollout.path.replacingOccurrences(of: "'", with: "''"))', 'Codex Desktop', 'user', 0);
            """)
        try execute(".codex-global-state.sqlite", """
            CREATE TABLE settings(scope TEXT, key TEXT, value TEXT);
            INSERT INTO settings VALUES ('global','electron-renderer-content-owner','"\(owner)"');
            INSERT INTO settings VALUES ('electron-owner-atoms:\(owner)','desktop-last-route-v1','{"route":"/local/\(thread)"}');
            """)
        try event("task_started", id: turn)
    }

    var presses = [String]()

    func indexBackground(source: String = "user") throws {
        let path = rollout.path.replacingOccurrences(of: "'", with: "''")
        try execute("state_5.sqlite", """
            INSERT INTO threads VALUES ('\(thread)', '\(path)', 'Codex Desktop', '\(source)', 0);
            """)
        try execute("thread_history_1.sqlite", """
            CREATE TABLE IF NOT EXISTS thread_turns(thread_id TEXT, status TEXT, started_at INTEGER, rollout_ordinal INTEGER);
            INSERT INTO thread_turns VALUES ('\(thread)','inProgress',\(Int(Date().timeIntervalSince1970)),1);
            """)
        try event("task_started", id: turn, fields: ["turn_attribution": ["turn_trigger": "composer"]])
    }

    func enqueue() throws {
        try execute("queue_1.sqlite", "CREATE TABLE queued_items(thread_id TEXT); INSERT INTO queued_items VALUES ('\(thread)');")
    }

    func changeOwner(_ login: CodexAccountSnapshot) throws {
        let owner = DesktopTaskContinuation.ownerKey(login)!
        try execute(".codex-global-state.sqlite", """
            UPDATE settings SET value='"\(owner)"' WHERE key='electron-renderer-content-owner';
            """)
    }

    func openRoute(for login: CodexAccountSnapshot) throws {
        let owner = DesktopTaskContinuation.ownerKey(login)!
        try execute(".codex-global-state.sqlite", """
            DELETE FROM settings WHERE scope='electron-owner-atoms:\(owner)' AND key='desktop-last-route-v1';
            INSERT INTO settings VALUES ('electron-owner-atoms:\(owner)','desktop-last-route-v1','{"route":"/local/\(thread)"}');
            """)
    }

    func selectRoute(_ threadID: String) throws {
        try execute(".codex-global-state.sqlite", """
            UPDATE settings SET value='{"route":"/local/\(threadID)"}' WHERE key='desktop-last-route-v1';
            """)
    }

    func event(_ kind: String, id: String, fields: [String: Any] = [:]) throws {
        var payload: [String: Any] = ["type": kind, "turn_id": id, "started_at": Int(Date().timeIntervalSince1970)]
        payload.merge(fields) { _, replacement in replacement }
        var row = try JSONSerialization.data(withJSONObject: ["type": "event_msg", "payload": payload], options: .sortedKeys)
        row.append(10)
        if !FileManager.default.fileExists(atPath: rollout.path) { try row.write(to: rollout); return }
        let log = try FileHandle(forWritingTo: rollout)
        defer { try? log.close() }
        try log.seekToEnd()
        try log.write(contentsOf: row)
    }

    private func execute(_ name: String, _ sql: String) throws {
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        guard sqlite3_open(home.appendingPathComponent(name).path, &db) == SQLITE_OK,
              sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw CheckFailure("Fixture database failed") }
    }
}

private struct FixtureAccount: Codable {
    var user: String
    var remaining: Int = 65
    var plan: String = "plus"

    func snapshot(at date: Date = Date()) -> CodexAccountSnapshot {
        CodexAccountSnapshot(email: user + "@example.invalid", plan: plan,
            primary: CodexQuotaWindow(remainingPercent: remaining, minutes: 300, resetsAt: nil),
            secondary: nil, fetchedAt: date, signedIn: true, ordinaryUsageAllowed: remaining > 0,
            quotaError: nil, accountID: "personal-" + user, userID: user)
    }

    func save(to file: URL) throws {
        try JSONEncoder().encode(self).write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions:0o600], ofItemAtPath: file.path)
    }

    static func serve() throws {
        guard let path = ProcessInfo.processInfo.environment["CODEX_HOME"] else { throw CheckFailure("Missing test home") }
        let directory = URL(fileURLWithPath: path)
        let credential = directory.appendingPathComponent("auth.json")
        let parent = directory.deletingLastPathComponent()
        func reply(_ payload: [String: Any]) throws {
            var data = try JSONSerialization.data(withJSONObject: payload)
            data.append(10)
            try FileHandle.standardOutput.write(contentsOf: data)
        }
        while let line = readLine() {
            let message = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]
            guard let id = message?["id"] as? Int else { continue }
            let response: [String: Any]
            switch message?["method"] as? String {
            case "initialize": response = ["codexHome": directory.path]
            case "thread/queue/list", "thread/queue/add", "thread/queue/start", "turn/start", "turn/steer":
                try Data().write(to: directory.appendingPathComponent("unexpected-submission"))
                throw CheckFailure("Switching must not submit to or wake the conversation queue")
            case "account/login/start":
                guard directory.lastPathComponent.hasPrefix(".oauth-") else { throw CheckFailure("OAuth outside a staging directory") }
                let link = "https://auth.openai.com/login?state=" + UUID().uuidString
                try reply(["id": id, "result": ["type":"chatgpt", "loginId":"test", "authUrl":link]])
                while !FileManager.default.fileExists(atPath: parent.appendingPathComponent("accept").path) {
                    Thread.sleep(forTimeInterval: 0.02)
                }
                try FileManager.default.copyItem(at: parent.appendingPathComponent("candidate.json"), to: credential)
                try reply(["method":"account/login/completed", "params":["loginId":"test", "success":true]])
                continue
            case "account/read":
                let once = directory.appendingPathComponent("internal-error-once")
                if FileManager.default.fileExists(atPath: once.path) {
                    try FileManager.default.removeItem(at: once)
                    try reply(["id": id, "error": ["code": -32603, "message": "internal error"]])
                    continue
                }
                if FileManager.default.fileExists(atPath: directory.appendingPathComponent("offline").path) {
                    try reply(["id": id, "error": ["code": -1, "message": "network unavailable"]])
                    continue
                }
                if let data = try? Data(contentsOf: credential) {
                    let a = try JSONDecoder().decode(Self.self, from: data).snapshot()
                    response = ["account":["type":"chatgpt", "email":a.email!, "planType":a.plan!],
                                "userId":a.userID!, "workspaceRouting":["chatgptAccountId":a.accountID!]]
                } else { response = ["account":NSNull(), "requiresOpenaiAuth":true] }
            case "account/rateLimits/read":
                while FileManager.default.fileExists(atPath: parent.appendingPathComponent("hold-quota").path) {
                    Thread.sleep(forTimeInterval: 0.02)
                }
                let identity = try JSONDecoder().decode(Self.self, from: Data(contentsOf: credential))
                response = ["ordinaryUsageAllowed":identity.remaining > 0,
                            "accountId":"personal-" + identity.user,
                            "rateLimits":["primary":["usedPercent":100 - identity.remaining, "windowDurationMins":300]]]
            case "config/read":
                response = ["config":["cli_auth_credentials_store":"file"], "layers":[["name":["type":"user"]]]]
            case "configRequirements/read": response = ["requirements":NSNull()]
            case "accountSession/list":
                response = ["activeSessionId":NSNull(), "sessions":[]]
            default: throw CheckFailure("Unexpected account RPC")
            }
            try reply(["id":id, "result":response])
        }
    }
}

private func checkGitHubUpdates(in directory: URL) throws {
    let path = "/AntonVanke/Switchly/releases/download/v0.20.0/Switchly.dmg"
    let digest = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
    let release = """
    {"tag_name":"v0.20.0","draft":false,"prerelease":false,
     "assets":[{"name":"Switchly.dmg","state":"uploaded","size":3,
     "browser_download_url":"https://github.com\(path)","digest":"sha256:\(digest)"}]}
    """
    func update(_ json: String, from version: String = "0.9.10") throws -> GitHubUpdate? {
        try GitHubUpdate.parse(Data(json.utf8), currentVersion: version)
    }
    guard let available = try update(release) else { throw CheckFailure("Expected a newer release") }
    try check(available.version == "0.20.0", "Compare numeric release components")
    try check(try update(release, from: "0.20.0") == nil, "Skip identical versions")
    try check(try update(release, from: "1.0.0") == nil, "Never downgrade")
    try check(try update(release.replacingOccurrences(of: "false", with: "true")) == nil, "Skip preview releases")
    for (key, replacement) in [("github.com", "example.com"), ("v0.20.0", "v0.20.0-beta"), (digest, "")] {
        do {
            _ = try update(release.replacingOccurrences(of: key, with: replacement))
            throw CheckFailure("Unexpected release accepted for \(key)")
        } catch UpdateFailure.release {}
    }
    let link = #"<li><a href="\#(path)">Switchly.dmg</a>"#
    let checksum = "<span>sha256:\(digest)</span></li>"
    try check(try GitHubUpdate.websiteDigest(link + checksum, path: path) == digest, "Read the DMG checksum when rate limited")
    do {
        _ = try GitHubUpdate.websiteDigest(link + "</li><li>" + checksum, path: path)
        throw CheckFailure("Do not use a neighboring asset's checksum")
    } catch UpdateFailure.release {}
    let image = directory.appendingPathComponent("Switchly.dmg")
    try Data("abc".utf8).write(to: image)
    try available.verify(image)
    try Data("abd".utf8).write(to: image)
    do {
        try available.verify(image)
        throw CheckFailure("Reject corrupt downloads of the expected size")
    } catch UpdateFailure.checksum {}
}

private func checkUpdateMirror(in directory: URL) async throws {
    for invalid in ["", "switchly.invalid", "http://relay.invalid", "relay.invalid/path", "u:p@host", "host?q", "host:65536"] {
        try check(UpdateMirror(host: invalid) == nil, "Only the configured HTTPS relay authority can serve updates")
    }
    let server = UpdateMirror(host: "relay.example.invalid:8443")!
    let gh = GitHubUpdate.imageURL(version: "1.2.3")
    let backup = server.image(version: "1.2.3")
    try check(backup.absoluteString == "https://relay.example.invalid:8443/updates/v1.2.3/Switchly.dmg", "Pin the selected version")
    var requests = [String]()
    let current: String? = try await UpdateMirror.preferGitHub(mirror: server) {
        requests.append("GitHub")
        return nil
    } fallback: { _ in
        requests.append("mirror")
        return "unexpected"
    }
    try check(current == nil && requests == ["GitHub"], "A current GitHub result must not be overridden by the relay")
    let detected = try await UpdateMirror.preferGitHub(mirror: server) {
        throw URLError(.timedOut)
    } fallback: { $0.root.lastPathComponent }
    try check(detected == "updates", "A failed version check may use the mirror")
    do {
        _ = try await UpdateMirror.preferGitHub(mirror: server) { throw URLError(.cancelled) } fallback: { _ in true }
        throw CheckFailure("Do not restart a cancelled check")
    } catch let error as URLError where error.code == .cancelled {}
    let release = GitHubUpdate(version: "1.2.3", url: gh, byteCount: 3,
                               sha256: "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    for failure in ["none", "timeout", "503", "corrupt", "redirect", "both"] {
        var attempted = [URL]()
        do {
            let file = try await release.verifiedDownload(mirror: server) { url in
                attempted.append(url)
                if failure == "timeout" && url == gh { throw URLError(.timedOut) }
                let source = url == gh ? "github" : "server"
                let path = directory.appendingPathComponent(source + ".dmg")
                let invalid = (url == gh && failure != "none") || failure == "both"
                try Data((invalid ? "bad" : "abc").utf8).write(to: path)
                let redirected = failure == "redirect" && url == backup
                return (path, HTTPURLResponse(url: redirected ? gh : url, statusCode: failure == "503" && url == gh ? 503 : 200,
                                              httpVersion: nil, headerFields: nil)!)
            }
            try check(!["both","redirect"].contains(failure), "Reject unauthenticated or corrupt server files")
            try release.verify(file)
            try FileManager.default.removeItem(at: file)
        } catch UpdateFailure.checksum where failure == "both" {
        } catch UpdateFailure.download where failure == "redirect" {}
        try check(attempted == (failure == "none" ? [gh] : [gh, backup]), "GitHub first, then the exact same release")
        for name in ["github.dmg", "server.dmg"] {
            try check(!FileManager.default.fileExists(atPath: directory.appendingPathComponent(name).path), "Clean failed transfers")
        }
    }
}

private func checkDownloadRetries(in directory: URL) async throws {
    let file = directory.appendingPathComponent("Switchly.dmg")
    let response = URLResponse(url: file, mimeType: nil, expectedContentLength: 3, textEncodingName: nil)
    var attempts = 0
    var retries = [Int]()
    let result = try await GitHubUpdate.downloadWithRetry {
        attempts += 1
        if attempts < 3 { throw URLError(.timedOut) }
        return (file, response)
    } onRetry: { retry, _ in retries.append(retry) }
    try check(attempts == 3 && retries == [1, 2] && result.0 == file, "Recover after two download timeouts")

    attempts = 0
    do {
        _ = try await GitHubUpdate.downloadWithRetry {
            attempts += 1
            throw URLError(.timedOut)
        } onRetry: { _, _ in }
        throw CheckFailure("Expected a timeout after the retry limit")
    } catch UpdateFailure.timeout {
        try check(attempts == 3, "Bound the number of download attempts")
    }

    attempts = 0
    do {
        _ = try await GitHubUpdate.downloadWithRetry {
            attempts += 1
            throw URLError(.cancelled)
        } onRetry: { _, _ in }
        throw CheckFailure("Expected a cancelled download")
    } catch let error as URLError where error.code == .cancelled {
        try check(attempts == 1, "Do not restart a cancelled download")
    }
}

@MainActor
private func checkBillingRecovery(in directory: URL) throws {
    let store = WorkspaceStore(directory: directory)
    let profile = UUID()
    var record = AccountRecord(snapshot: FixtureAccount(user: "subscriber").snapshot())
    record.browserProfileID = profile
    record.browserStatus = .signedIn
    record.subscriptionActiveUntil = Date().addingTimeInterval(-172_800)
    var revoked = record
    revoked.signedIn = false
    revoked.browserProfileID = UUID()
    try store.save(WorkspaceState(accounts: [1: record, 2: revoked]))
    let model = AppModel(store: store, accounts: CodexAccounts(baseDirectory: directory.appendingPathComponent("Profiles")),
                         originalHome: directory)
    var rechecked = false
    try check(model.billingProfiles(manual: true) == [profile],
              "Do not probe an unauthorized account even on a manual billing refresh")
    model.billingLoginChanged = { [weak model] id in
        rechecked = id == profile && model?.billingProfiles(manual: false) == [profile]
        model?.setBillingProgress(nil, profile: id)
    }
    model.setBillingProgress(.checking, profile: profile)
    try check(model.slots.first?.billingState == .checking, "Show a running billing check")
    let unavailable = WorkspaceReply(kind: "billing", profile: profile, billingIssue: .offline)
    model.setBillingProgress(model.receivedBilling(unavailable, profile: profile), profile: profile)
    try check(model.slots.first?.billingState == .offline && model.slots.first?.webStatus == .signedIn,
              "A temporary outage must not end the web session")
    let expired = WorkspaceReply(kind: "billing", profile: profile, status: .expired, billingIssue: .login)
    model.setBillingProgress(model.receivedBilling(expired, profile: profile), profile: profile)
    try check(model.slots.first?.billingState == .login && model.billingProfiles(manual: true).isEmpty &&
              store.load().accounts[1]?.signedIn == true, "Web login expiry does not invalidate Codex")
    model.receivedWebStatus(.signedIn, profile: profile)
    try check(rechecked && model.slots.first?.billingState == .pending, "Recheck as soon as the owner logs in")
    let date = SubscriptionDateRecord(date: Date().addingTimeInterval(864_000), kind: .renewal, source: .billing)
    let verified = WorkspaceReply(kind: "billing", profile: profile, status: .signedIn, email: record.email,
                                  billingPeriod: BillingPeriod(plan: "plus", day: date))
    try check(model.receivedBilling(verified, profile: profile) == nil &&
              model.slots.first?.subscriptionPending == false && model.slots.first?.subscriptionExpiresAt == date.date,
              "Replace the pending label only with the verified date")
}

@main enum WorkflowChecks {
    @MainActor
    static func main() async throws {
        if CommandLine.arguments.dropFirst().first == "app-server" {
            try FixtureAccount.serve()
            return
        }
        let fm = FileManager.default
        let temp = fm.temporaryDirectory.appendingPathComponent("GPT20X-workflow-" + UUID().uuidString)
        defer { try? fm.removeItem(at: temp) }
        let home = temp.appendingPathComponent("original")
        let profiles = temp.appendingPathComponent("Profiles")
        try fm.createDirectory(at: home, withIntermediateDirectories: true)
        try fm.createDirectory(at: profiles, withIntermediateDirectories: true)
        try checkBillingRecovery(in: temp.appendingPathComponent("Billing"))
        try checkGitHubUpdates(in: temp)
        try await checkDownloadRetries(in: temp)
        try await checkUpdateMirror(in: temp)
        let accounts = CodexAccounts(baseDirectory: profiles, executable: URL(fileURLWithPath: CommandLine.arguments[0]))
        let store = WorkspaceStore(directory: temp.appendingPathComponent("State"))
        let consent = profiles.appendingPathComponent("accept")
        let candidate = profiles.appendingPathComponent("candidate.json")
        let browser = BrowserFixture()
        let lifecycle = FixtureDesktop(bundle: temp.appendingPathComponent("Dummy.app"))
        let switcher = DesktopAccountSwitch(lifecycle: lifecycle)
        let activeTask = FixtureTask(home: home)
        let target = FixtureAccount(user: "manual-new").snapshot()
        let handoff = DesktopTaskContinuation(home: home) { link, reopened in
            guard reopened.process == lifecycle.process else { return false }
            try? activeTask.openRoute(for: target)
            activeTask.links.append(link)
            return true
        }
        let model = AppModel(store: store, accounts: accounts, originalHome: home,
                             desktopSwitch: switcher, taskContinuation: handoff) { url in
            guard url.host == "auth.openai.com" else { return false }
            browser.opens += 1
            if browser.grantsConsent { return fm.createFile(atPath: consent.path, contents: Data()) }
            return true
        }
        try check(model.slots.isEmpty && model.currentSlot == nil, "An empty history must have zero rows")
        for n in 1...9 { model.receivedLogin(FixtureAccount(user: "user-" + String(n)).snapshot()) }
        try check(model.slots.count == 9 && model.currentSlot == 9, "Observed identities grow beyond six")
        let ninth = FixtureAccount(user: "user-9")
        try ninth.save(to: home.appendingPathComponent("auth.json"))
        model.receivedLogin(ninth.snapshot())
        model.activate(2)
        try check(model.selectedSlot == 2 && model.currentSlot == 9 && browser.opens == 0, "Selection must not claim a live switch")
        try check(model.notice == nil && !model.busy, "Viewing account details does not show a redundant selection banner")
        let date = Calendar.current.date(from: DateComponents(year: 2027, month: 1, day: 16))!
        model.setManualExpiry(date, for: 2, renewal: true)
        try overviewChecks(model: model)
        try check(model.slots[1].subscriptionIsRenewal && model.slots[1].subscriptionExpiresAt.map { Calendar.current.isDate($0, inSameDayAs: date) } == true,
                  "A manually recorded renewal is visible on the selected account")
        model.receivedLogin(FixtureAccount(user: "stale").snapshot(at: .distantPast))
        try check(model.slots.count == 9 && model.currentSlot == 9, "Ignore stale observations")

        try FixtureAccount(user: "user-2").save(to: candidate)
        model.addAccount(using: .systemDefault)
        model.addAccount(using: .systemDefault)
        try await wait { !model.busy }
        let second = try store.load()
        guard let secondProfile = second.profileID(for: 2) else { throw CheckFailure("Missing profile for linked account") }
        try check(browser.opens == 1 && model.slots.count == 9 && model.slots[1].hasAuthorization,
                  "Authorizing a known account should add a profile without a second row")
        try check(model.currentSlot == 9 && second.originalSlot == 9, "Independent OAuth must not change the default login")
        try fm.removeItem(at: consent)
        model.addAccount(using: .systemDefault)
        try await wait { !model.busy }
        try check(accounts.profileIDs() == [secondProfile], "Repeat authorization must reuse a valid saved login")

        try fm.removeItem(at: consent)
        try FixtureAccount(user: "manual-new").save(to: candidate)
        model.addAccount(using: .systemDefault)
        try await wait { !model.busy }
        let tenth = try store.load()
        try check(model.slots.count == 10 && tenth.accounts[10]?.userID == "manual-new" && model.currentSlot == 9,
                  "A new manual login adds exactly one row, keeping the current login")
        try FixtureAccount(user: "user-2", remaining: 0).save(to: accounts.home(for: secondProfile).appendingPathComponent("auth.json"))
        model.refresh()
        try await wait { !model.refreshing }
        try check(model.slots[1].state == .exhausted && browser.opens == 3, "Refresh updates independent quota without a browser")

        try check(model.remoteAccountIssue == nil, "Another account cannot suspend phone conversations")
        try fm.removeItem(at: consent)
        browser.grantsConsent = false
        model.addAccount(using: .systemDefault)
        try await wait { browser.opens == 4 }
        model.receivedLogin(FixtureAccount(user: "parallel-observation").snapshot())
        model.cancelOperation()
        try await wait { !model.busy }
        try check(model.slots.count == 11 && accounts.profileIDs().count == 2,
                  "Cancel adds no placeholder and retains identities discovered during OAuth")
        let entries = try fm.contentsOfDirectory(atPath: profiles.path)
        try check(!entries.contains(where: { $0.hasPrefix(".oauth-") }), "Cancelled credentials must leave no staging directory")
        let reopened = AppModel(store: store, accounts: accounts, originalHome: home)
        try check(reopened.slots.count == 11 && reopened.currentSlot == nil && reopened.slots[1].hasAuthorization,
                  "History and authorization survive restart; current login needs a fresh observation")
        try check(reopened.slots[1].subscriptionExpiresAt.map { Calendar.current.isDate($0, inSameDayAs: date) } == true && reopened.slots[1].subscriptionExpiryIsManual,
                  "Independent authentication and quota polling preserve the recorded subscription date")
        reopened.setManualExpiry(nil, for: 2)
        try check(reopened.slots[1].subscriptionExpiresAt == nil, "The user can clear a manual date")
        var period = FixtureAccount(user: "user-2").snapshot()
        period.subscriptionActiveUntil = Date().addingTimeInterval(86_400 * 10)
        reopened.receivedLogin(period)
        reopened.setManualExpiry(date, for: 2, renewal: true)
        try check(reopened.slots[1].subscriptionExpiryIsManual && reopened.slots[1].subscriptionIsRenewal,
                  "A manual renewal overrides an available provider date")
        reopened.setManualExpiry(nil, for: 2)
        let automatic = reopened.slots[1]
        try check(automatic.subscriptionExpiresAt == period.subscriptionActiveUntil &&
                  !automatic.subscriptionExpiryIsManual && !automatic.subscriptionIsRenewal,
                  "Clearing the manual date restores the provider's paid-through date")
        try check(automatic.subscriptionTitle(on: Date().addingTimeInterval(86_400 * 12)) == "上期有效至",
                  "Previous periods carry a historical label without implying cancellation")
        var previousPeriod = AccountRecord(snapshot: period)
        previousPeriod.plan = "pro"
        previousPeriod.subscriptionActiveUntil = Date().addingTimeInterval(-172_800)
        let pendingBilling = AppModel.present(id: 2, record: previousPeriod)
        try check(pendingBilling.subscriptionPending && pendingBilling.subscriptionDay == nil && pendingBilling.subscriptionExpiresAt == nil,
                  "Hide last period until the current billing date is confirmed")
        let verified = SubscriptionDateRecord(date: Date().addingTimeInterval(864_000), kind: .renewal, source: .billing)
        previousPeriod.billingPeriod = BillingPeriod(plan: "pro", day: verified)
        previousPeriod.billingCheckedAt = Date()
        let confirmed = AppModel.present(id: 2, record: previousPeriod)
        try check(!confirmed.subscriptionPending && confirmed.subscriptionIsRenewal && !confirmed.subscriptionExpiryIsManual &&
                  confirmed.subscriptionExpiresAt == verified.date, "Both clients get the verified renewal meaning")
        previousPeriod.subscriptionDate = SubscriptionDateRecord(date: date, kind: .expiration)
        let edited = AppModel.present(id: 2, record: previousPeriod)
        try check(edited.subscriptionExpiryIsManual && !edited.subscriptionIsRenewal, "A manual date still overrides the billing page")
        // Exercise the actual opaque file transaction through the normal menu action.
        // No live desktop object is reachable: only this fixture can be closed or launched.
        model.refresh()
        try await wait { !model.refreshing }
        model.switchAccount(1)
        try check(!model.busy && model.notice?.contains("授权") == true, "Historical accounts must explain how to enable switching")
        model.switchAccount(2, waitForTask: true)
        try await wait { !model.busy }
        try check(lifecycle.quits == 0, "Unknown task state cannot trigger a scheduled quit")
        model.switchAccount(2)
        try await wait { !model.busy }
        let manualLogin = try await accounts.readOriginal(home: home)
        try check(lifecycle.quits == 1 && lifecycle.launches == 1 && model.currentSlot == 2 &&
                  manualLogin.userID == "user-2" && model.slots[1].state == .exhausted,
                  "A manual switch reopens once with the selected account, even if its quota is exhausted")
        model.switchAccount(2)
        try await wait { !model.busy }
        try check(lifecycle.quits == 1 && model.notice?.contains("当前") == true, "The current account gives feedback without a redundant restart")
        try check(model.remoteAccountIssue?.contains("额度已用尽") == true, "Phone reports exhausted quota on the active account")
        let formerLogin = FixtureAccount(user: "user-2").snapshot()
        try activeTask.prepare(source: formerLogin)
        let ticket = await handoff.capture(login: formerLogin, process: lifecycle.process!)
        try check(ticket?.threadID == activeTask.thread, "Use the actual desktop route ID, not the rollout suffix")
        let wrongOwner = await handoff.capture(login: ninth.snapshot(), process: lifecycle.process!)
        try check(wrongOwner == nil, "Do not choose a different owner's desktop route")
        guard let ticket, let beforeSwitch = lifecycle.process else { throw CheckFailure("Missing active task") }
        try await checkQuotaInterruption(handoff, fixture: activeTask, login: formerLogin, process: beforeSwitch)
        let activity = await handoff.activity(of: ticket, login: formerLogin)
        let idle = await handoff.canSwitchWhileIdle(login: formerLogin, process: beforeSwitch)
        try check(activity == .working && !idle, "The selected task is running")
        func waitForSwitchRequest() async throws {
            try await wait { model.waitingForTask || !model.busy }
            try check(model.busy && lifecycle.quits == 1, "Waiting keeps the old desktop alive")
        }
        model.switchAccount(10, waitForTask: true)
        try await waitForSwitchRequest()
        model.cancelOperation()
        try await wait { !model.busy }
        try check(model.currentSlot == 2 && lifecycle.quits == 1, "Cancelling a scheduled switch keeps the current account")

        model.switchAccount(10, waitForTask: true)
        try await waitForSwitchRequest()
        try activeTask.selectRoute(UUID().uuidString.lowercased())
        try await wait { !model.busy }
        try check(model.currentSlot == 2 && lifecycle.quits == 1, "Selecting another thread cancels the pending switch")
        try activeTask.selectRoute(activeTask.thread)
        model.switchAccount(10, waitForTask: true)
        try await waitForSwitchRequest()
        try activeTask.event("task_started", id: UUID().uuidString.lowercased())
        try await wait { !model.busy }
        try check(model.currentSlot == 2 && lifecycle.quits == 1, "A new turn cancels the pending switch")

        try activeTask.event("task_started", id: ticket.turnID)
        lifecycle.onLaunch = { try activeTask.changeOwner(target) }
        model.switchAccount(10, waitForTask: true)
        try await waitForSwitchRequest()
        try activeTask.event("task_complete", id: ticket.turnID)
        let finished = await handoff.activity(of: ticket, login: formerLogin)
        let nowIdle = await handoff.canSwitchWhileIdle(login: formerLogin, process: beforeSwitch)
        try check(finished == .finished && nowIdle, "Only a completed or stopped task is eligible for a deferred switch")
        try await wait { !model.busy }
        lifecycle.onLaunch = nil
        let location = "codex://threads/" + ticket.threadID
        try check(activeTask.links.map(\.absoluteString) == [location], "Finishing the original task only opens its conversation")

        guard let live = lifecycle.process else { throw CheckFailure("Missing reopened desktop") }
        let result = DesktopSwitchResult(wasRunning: true, bundle: lifecycle.bundle, process: live)
        try activeTask.event("turn_aborted", id: ticket.turnID)
        let aborted = await handoff.resume(ticket, login: target, desktop: result)
        try check(aborted == .interrupted && activeTask.links.map(\.absoluteString) == [location, location],
                  "Opening a stopped task must report its actual state")
        let withoutDesktop = DesktopTaskContinuation(home: home) { _, _ in false }
        let failed = await withoutDesktop.resume(ticket, login: target, desktop: result)
        try check(failed == .unavailable, "Failed navigation does not announce execution")
        let recoveredByDesktop = DesktopTaskContinuation(home: home) { _, _ in
            try? activeTask.event("task_started", id: ticket.turnID)
            return true
        }
        let natural = await recoveredByDesktop.resume(ticket, login: target, desktop: result)
        try check(natural == .running, "A new lifecycle event for the same turn confirms native recovery")
        try activeTask.event("turn_aborted", id: ticket.turnID, fields: ["reason": "shutdown"])
        let delayed = DesktopTaskContinuation(home: home) { _, _ in true }
        let startEvent = Task { @MainActor in
            try await Task.sleep(for: .milliseconds(220))
            try activeTask.event("task_started", id: UUID().uuidString.lowercased(),
                                 fields: ["turn_attribution": ["turn_trigger": "resume_interrupted_task"]])
        }
        let resumed = await delayed.resume(ticket, login: target, desktop: result)
        try await startEvent.value
        try check(resumed == .running, "Desktop may resume the same conversation asynchronously under a new turn ID")
        let recaptured = await delayed.capture(login: target, process: live)
        try check(recaptured != nil, "A resumed task stays eligible for the next switch")
        try activeTask.event("task_started", id: UUID().uuidString.lowercased())
        let different = await handoff.resume(ticket, login: target, desktop: result)
        try check(different == .noAction && activeTask.links.count == 2, "Leave a newer turn alone")
        try check(!fm.fileExists(atPath: home.appendingPathComponent("unexpected-submission").path),
                  "No confirmation or recovery step may enqueue or start a message")
        try check(model.currentSlot == 10 && lifecycle.quits == 2 && lifecycle.launches == 2,
                  "Switch through the view model, verify the captured target, and reopen exactly once")
        try check(model.remoteAccountIssue == nil, "Switching to an available account releases the previous quota notice")
        let savedCurrent = try store.load()
        try check(savedCurrent.profileID(for: 9) != nil, "Switching away must preserve the original login for return")
        model.switchAccount(9)
        try await wait { !model.busy }
        try check(model.currentSlot == 9 && lifecycle.launches == 3 && browser.opens == 4, "Switch back without another browser flow")
        lifecycle.failNextLaunch = true
        model.switchAccount(10)
        try await wait { !model.busy }
        let restored = try await accounts.readOriginal(home: home)
        try check(restored.userID == "user-9" && model.currentSlot == 9 && lifecycle.process != nil,
                  "After a failed relaunch, restore the former login and desktop")
        try check(!fm.fileExists(atPath: store.directory.appendingPathComponent("SwitchRecovery").path),
                  "Completed and rolled back operations clean their recovery folder")
        lifecycle.process = nil
        let quitsBeforeLaunch = lifecycle.quits
        let launchesBeforeLaunch = lifecycle.launches
        model.switchAccount(10)
        try await wait { !model.busy }
        let launchedLogin = try await accounts.readOriginal(home: home)
        try check(model.currentSlot == 10 && launchedLogin.userID == target.userID &&
                  lifecycle.quits == quitsBeforeLaunch && lifecycle.launches == launchesBeforeLaunch + 1,
                  "An already-closed desktop launches exactly once with the selected login")
        browser.grantsConsent = true
        let beforeMismatch = accounts.profileIDs()
        model.authorizeAccount(2, using: .systemDefault)
        try await wait { !model.busy }
        try check(browser.opens == 5 && accounts.profileIDs() == beforeMismatch && model.notice?.contains("另一个账号") == true,
                  "Targeted reauthorization cannot replace a different account")
        let observed = FixtureAccount(user: "observed-live")
        try observed.save(to: home.appendingPathComponent("auth.json"))
        reopened.startMonitoring()
        try await wait { reopened.slots.contains { $0.email == observed.snapshot().email && $0.hasAuthorization } }
        reopened.stopMonitoring()
        try check(browser.opens == 5 && reopened.slots.count == 12, "An ordinary live login is remembered without opening a browser")
        let verifiedID = reopened.currentSlot
        try Data().write(to: home.appendingPathComponent("internal-error-once"))
        let retried = try await accounts.readOriginal(home: home)
        try check(retried.signedIn && retried.email == observed.snapshot().email, "Transient internal errors retry the read")
        try check(!CodexAccountError.rpc(-32603).localizedDescription.contains("-32603"), "Present an actionable service error")
        let offline = home.appendingPathComponent("offline")
        try Data().write(to: offline)
        reopened.refresh()
        try await wait { !reopened.refreshing }
        try check(verifiedID != nil && reopened.currentSlot == verifiedID && reopened.notice == CodexAccountError.network.localizedDescription,
                  "A failed manual identity request keeps the verified account and displays one connection error")
        try fm.removeItem(at: offline)
        reopened.refresh()
        try await wait { !reopened.refreshing }
        try check(reopened.currentSlot == verifiedID && reopened.notice == nil, "Recovery clears the transient connection error")
        try fm.removeItem(at: home.appendingPathComponent("auth.json"))
        reopened.refresh()
        try await wait { !reopened.refreshing }
        try check(reopened.currentSlot == nil, "A verified sign-out still clears the current account")
        DesktopResumeControlChecks.run()
        try await resumeChecks(in: temp.appendingPathComponent("Resume"))
        try await automaticQuotaSwitch(in: temp.appendingPathComponent("AutoSwitch"), executable: URL(fileURLWithPath: CommandLine.arguments[0]))
        try quotaSchedule()
        try displayPeriods()
        try expiryAlerts()
        try sharedSettings()
        let permissionSuite = "local.switchly.access-tests." + UUID().uuidString
        let accessDefaults = UserDefaults(suiteName: permissionSuite)!
        defer { accessDefaults.removePersistentDomain(forName: permissionSuite) }
        let workspace = AccountWorkspaceWindow(model: model, defaults: accessDefaults)
        var prompts = 0
        workspace.requestInitialAccess(trusted: { false }, prompt: { prompts += 1 })
        workspace.requestInitialAccess(trusted: { false }, prompt: { prompts += 1 })
        try check(prompts == 1 && !accessDefaults.bool(forKey: "resumeAfterSwitch"),
                  "Request access once without turning on desktop control")
        accessDefaults.removePersistentDomain(forName: permissionSuite)
        workspace.requestInitialAccess(trusted: { true }, prompt: { prompts += 1 })
        workspace.requestInitialAccess(trusted: { false }, prompt: { prompts += 1 })
        try check(prompts == 1, "Honor an existing grant and later revocation")
        let pending = model.remote.settingsState(trusted: { false })
        let granted = model.remote.settingsState(trusted: { true })
        try check(pending.accessibilityTrusted == false && granted.accessibilityTrusted == true &&
                  pending.desktopTasksEnabled == granted.desktopTasksEnabled && prompts == 1,
                  "Settings must check the calling app without prompting or changing the phone permission")
        try await accountAuthenticator(in: temp.appendingPathComponent("Authenticator"), accounts: accounts, home: home)
        try await LoginLinkChecks.run(in: temp.appendingPathComponent("LoginLinks"),
                                      executable: URL(fileURLWithPath: CommandLine.arguments[0]), candidate: candidate)
        print("Workflow checks passed: enrollment, dates, reset scheduling, A → B → A, deferred and quota-triggered switching, original conversation recovery, zero queue submissions, rollback and automatic capture.")
    }

    @MainActor
    private static func overviewChecks(model: AppModel) throws {
        var preferences = WorkspaceSettingsPreferences()
        preferences.hideAccountAddresses = true
        preferences.currentAccountFirst = true
        let dashboard = model.makeUsageDashboard()
        let snapshot = dashboard.overview(model: model, preferences: preferences)
        try check(snapshot.current?.id == 9 && snapshot.accounts.first?.current == true, "Use the signed-in account in overview")
        try check(snapshot.accounts.allSatisfy { !$0.name.contains("@") && $0.badge == nil }, "No private identities in the hidden overview")
        let second = snapshot.accounts.first { $0.id == 2 }
        try check(second?.day == "2027-01-16" && second?.dayTitle == "订阅续费", "Overview preserves the renewal date")
        let wire = try JSONEncoder().encode(snapshot)
        try check(try JSONDecoder().decode(DashboardOverview.self, from: wire) == snapshot, "Overview helper round-trip")
        try check(DashboardTab.allCases.first == .overview, "Overview opens first")
        let initial = dashboard.presentation(model: model)
        try check(initial.overview != nil && initial.accounts.isEmpty && initial.sessions == nil &&
                  initial.speed == nil && !initial.loading, "No history or official usage query for an overview snapshot")
        var active = PanelSlot(id: 1, primary: .init(remaining: 9, window: "5 小时", minutes: 300),
                               secondary: .init(remaining: 88, window: "7 天", minutes: 10080),
                               state: .ready, hasAuthorization: true)
        let expired = PanelSlot(id: 2, state: .expired, hasAuthorization: true)
        func state(_ tasks: DesktopActivity = .init(), switching: Bool = false) -> ActivityIndicator {
            .resolve(tasks, accounts: [active, expired], current: 1, switching: switching)
        }
        let pending = state(.init(waiting: 2, executing: 2, thinking: 1), switching: true)
        try check(pending.kind == .waiting && pending.count == 2 && pending.running == 3, "Pending questions take priority")
        try check(state(.init(executing: 1, thinking: 1)).kind == .working &&
                  state(.init(thinking: 1)).kind == .thinking && state(.init(reconnecting: 1)).kind == .reconnecting,
                  "Active tasks precede account alerts")
        try check(state(switching: true).kind == .switching && state().kind == .authorization, "Account status after tasks settle")
        active.state = .exhausted
        try check(state().kind == .quota, "Prioritize the current account when depleted")
        active.state = .ready
        try check(ActivityIndicator.resolve(.init(), accounts: [active], current: 1, switching: false).kind == .idle,
                  "No task or account notice")
        active.subscriptionExpiresAt = .now
        try check(ActivityIndicator.resolve(.init(), accounts: [active], current: 1, switching: false).kind == .billing,
                  "Upcoming subscription notice")
        preferences.quotaPeriod = QuotaPeriod.week.rawValue
        let row = active.overviewRow(current: true, name: "账号 01", preferences: preferences, now: .now)
        try check(row.quota?.remaining == 88 && row.windows.count == 2, "Account and overview use the same quota period")
        print("Menu bar and overview checks passed: priority, privacy, renewal, quota selection and helper snapshots.")
    }

    private static func expiryAlerts() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        let start = cal.date(from: DateComponents(year: 2026, month: 3, day: 7, hour: 23))!
        var slot = PanelSlot(id: 1)
        try check(slot.subscriptionReminder(on: start, calendar: cal) == nil, "Unknown date has no reminder")
        for (offset, label) in [(0, "今天到期"), (1, "明天到期"), (3, "3 天后到期")] {
            slot.subscriptionExpiresAt = cal.date(byAdding: .day, value: offset, to: cal.startOfDay(for: start))
            try check(slot.subscriptionReminder(on: start, calendar: cal) == label, "Calendar-day expiry reminder")
        }
        slot.subscriptionIsRenewal = true
        try check(slot.subscriptionReminder(on: start, calendar: cal) == "3 天后续费", "Keep renewals distinct")
        for outside in [-1, 4] {
            slot.subscriptionExpiresAt = cal.date(byAdding: .day, value: outside, to: start)
            try check(slot.subscriptionReminder(on: start, calendar: cal) == nil, "Skip historical and later dates")
        }
    }

    @MainActor
    private static func resumeChecks(in home: URL) async throws {
        let login = FixtureAccount(user: "resume").snapshot()
        let desktop = DesktopSwitchResult(wasRunning: true, bundle: home, process: .init(pid: 987, launched: .now))
        let task = FixtureTask(home: home)
        try task.prepare(source: login)
        let controls = DesktopTaskContinuation.Controls(hasAccess: { true }, press: { _, id, verify in
            guard verify() else { return false }
            await MainActor.run { task.presses.append(id) }
            return true
        }, timeout: .seconds(1))
        let continuation = DesktopTaskContinuation(home: home, controls: controls) { _, _ in true }
        guard let ticket = await continuation.capture(login: login, process: desktop.process) else {
            throw CheckFailure("No foreground task to resume")
        }
        for succeeded in [true, false] {
            let quick = FixtureTask(home:home)
            try quick.indexBackground()
            try task.selectRoute(quick.thread)
            guard let original = await continuation.capture(login:login, process:desktop.process) else {
                throw CheckFailure("Missing short task")
            }
            let immediate = DesktopTaskContinuation(home:home, controls:.init(hasAccess:{ true }, press:{ _, id, verify in
                guard verify() else { return false }
                return await MainActor.run {
                    let execution = UUID().uuidString.lowercased()
                    quick.presses.append(id)
                    try? quick.event("task_started", id:execution, fields:["turn_attribution":["turn_trigger":"resume_interrupted_task"]])
                    try? quick.event("task_complete", id:execution, fields:succeeded ? [:] : ["error":["codex_error_info":"other"]])
                    return true
                }
            },timeout:.seconds(1))) { _,_ in true }
            let result = await immediate.resume(original,login:login,desktop:desktop,automatically:true)
            try check(result == (succeeded ? .completed : .interrupted) && quick.presses == [quick.thread],
                      "A native resume ending between two polls must report its own completion or failure")
        }
        for sameID in [false, true] {
            let fast = FixtureTask(home:home)
            try fast.indexBackground()
            try task.selectRoute(fast.thread)
            guard let pending = await continuation.capture(login:login,process:desktop.process) else {
                throw CheckFailure("Missing task before automatic recovery")
            }
            let execution = sameID ? fast.turn : UUID().uuidString.lowercased()
            try fast.event("task_started", id:execution, fields:["turn_attribution":["turn_trigger":"app_update_resume"]])
            try fast.event("task_complete", id:execution)
            let result = await continuation.resume(pending,login:login,desktop:desktop,automatically:true)
            try check(result == .completed && task.presses.isEmpty,
                      "A native recovery may complete before account verification returns. Never press again.")
        }
        try task.selectRoute(task.thread)
        let child = FixtureTask(home: home)
        try child.indexBackground(source: "subagent")
        let ended = FixtureTask(home: home)
        try ended.indexBackground()
        try ended.event("task_complete", id: ended.turn)
        let other = FixtureTask(home: home)
        try other.indexBackground()
        let additional = await continuation.backgroundTasks(login: login, process: desktop.process, excluding: task.thread)
        try check(additional.map(\.threadID) == [other.thread], "A stale history row or subagent cannot trigger background recovery")

        let disabled = DesktopTaskContinuation(home: home, controls: .init(hasAccess: { false }, press: controls.press)) { _, _ in true }
        let denied = await disabled.resume(ticket, login: login, desktop: desktop, automatically: true)
        try check(denied == .permission && task.presses.isEmpty, "Missing Accessibility access does not prevent navigation")
        let uncertain = await continuation.resume(ticket, login: login, desktop: desktop, automatically: true)
        try check(uncertain == .unconfirmed && task.presses == [task.thread], "An unconfirmed press is never repeated or announced as success")
        try task.enqueue()
        let queued = await continuation.resume(ticket, login: login, desktop: desktop, automatically: true)
        try check(queued == .interrupted && task.presses.count == 1, "A queued message must be left alone")
        try task.event("turn_aborted", id: ticket.turnID, fields: ["reason": "interrupted"])
        let stopped = await continuation.resume(ticket, login: login, desktop: desktop, automatically: true)
        try check(stopped == .interrupted && task.presses.count == 1, "An explicit stop cannot be overridden")
        try task.event("task_complete", id: ticket.turnID)
        let finished = await continuation.resume(ticket, login: login, desktop: desktop, automatically: true)
        try check(finished == .opened && task.presses.count == 1, "A completed task only reopens")
        let changed = DesktopTaskContinuation(home: home, controls: controls) { _, _ in
            try? other.event("task_started", id: UUID().uuidString.lowercased())
            return true
        }
        try task.selectRoute(other.thread)
        let superseded = await changed.resume(additional[0], login: login, desktop: desktop, automatically: true)
        try check(superseded == .opened && task.presses.count == 1, "A new user turn does not count as a native resume")
    }

    @MainActor
    private static func automaticQuotaSwitch(in root: URL, executable: URL) async throws {
        let fm = FileManager.default
        let home = root.appendingPathComponent("source")
        let profiles = root.appendingPathComponent("Profiles")
        let source = FixtureAccount(user: "auto-source", remaining: 0)
        let target = FixtureAccount(user: "auto-target", remaining: 75)
        try fm.createDirectory(at: home, withIntermediateDirectories: true)
        try source.save(to: home.appendingPathComponent("auth.json"))
        let accounts = CodexAccounts(baseDirectory: profiles, executable: executable)
        let targetHome = try accounts.home(for: 2)
        try target.save(to: targetHome.appendingPathComponent("auth.json"))
        let store = WorkspaceStore(directory: root.appendingPathComponent("State"))
        var state = WorkspaceState()
        _ = state.recordOriginal(source.snapshot())
        _ = state.registerProfile(target.snapshot(), profileID: 2)
        try store.save(state)
        let suite = "local.gpt20x.auto-switch-test." + UUID().uuidString
        let prefs = UserDefaults(suiteName: suite)!
        defer { prefs.removePersistentDomain(forName: suite) }
        let lifecycle = FixtureDesktop(bundle: root.appendingPathComponent("Dummy.app"))
        let task = FixtureTask(home: home)
        try task.prepare(source: source.snapshot())
        let other = FixtureTask(home: home)
        try other.indexBackground()
        let controls = DesktopTaskContinuation.Controls(hasAccess: { true }, press: { process, id, verify in
            guard verify() else { return false }
            return await MainActor.run {
                guard process == lifecycle.process, [other.thread, task.thread].contains(id) else { return false }
                task.presses.append(id)
                let page = id == task.thread ? task : other
                try? page.event("task_started", id: UUID().uuidString.lowercased(),
                                fields: ["turn_attribution": ["turn_trigger": "resume_interrupted_task"]])
                return true
            }
        })
        let continuation = DesktopTaskContinuation(home: home, controls: controls) { url, desktop in
            guard desktop.process == lifecycle.process else { return false }
            task.links.append(url)
            try? task.openRoute(for: target.snapshot())
            try? task.selectRoute(url.lastPathComponent)
            return true
        }
        lifecycle.onQuit = {
            try other.event("turn_aborted", id: other.turn,
                            fields: ["reason": "interrupted", "completed_at": Int(Date().timeIntervalSince1970)])
        }
        lifecycle.onLaunch = { try task.changeOwner(target.snapshot()) }
        prefs.set(true, forKey: "resumeAfterSwitch")
        let model = AppModel(store: store, accounts: accounts, originalHome: home,
                             desktopSwitch: DesktopAccountSwitch(lifecycle: lifecycle), taskContinuation: continuation,
                             preferences: prefs)
        model.receivedLogin(source.snapshot())
        let armed = Date().addingTimeInterval(-2)
        func stoppedTurn() throws {
            let id = UUID().uuidString.lowercased()
            try task.event("task_started", id: id)
            try task.event("task_complete", id: id, fields: [
                "completed_at": Int(Date().timeIntervalSince1970),
                "error": ["codex_error_info": "usage_limit_exceeded"]
            ])
        }
        func expectNoSwitch(_ reason: String) async throws {
            await model.checkAutomaticSwitch(armedAt: armed)
            try await wait { !model.busy }
            try check(lifecycle.quits == 0 && model.currentSlot == 1 && task.links.isEmpty, reason)
        }
        prefs.set(true, forKey: "switchOnQuotaStop")
        try await expectNoSwitch("Zero usage during active work does not close the desktop")
        try task.event("task_complete", id: task.turn, fields: ["completed_at": Int(Date().timeIntervalSince1970)])
        try await expectNoSwitch("Normal completion must not switch accounts")
        let canceled = UUID().uuidString.lowercased()
        try task.event("task_started", id: canceled)
        try task.event("turn_aborted", id: canceled)
        try await expectNoSwitch("User interruption must not switch accounts")
        try stoppedTurn()
        prefs.set(false, forKey: "switchOnQuotaStop")
        try await expectNoSwitch("Automatic switching requires the preference")
        prefs.set(true, forKey: "switchOnQuotaStop")
        try task.selectRoute(UUID().uuidString.lowercased())
        try await expectNoSwitch("A failure outside the selected conversation must not switch")
        try task.selectRoute(task.thread)
        try task.event("task_started", id: UUID().uuidString.lowercased())
        try await expectNoSwitch("New work supersedes an earlier limit failure")
        try stoppedTurn()
        try FixtureAccount(user: target.user, remaining: 0).save(to: targetHome.appendingPathComponent("auth.json"))
        try await expectNoSwitch("A stale positive target quota cannot trigger a switch")
        try stoppedTurn()
        try FixtureAccount(user: target.user, remaining: 100, plan: "free").save(to: targetHome.appendingPathComponent("auth.json"))
        try await expectNoSwitch("A free account with 100% quota must not be an automatic destination")
        try stoppedTurn()
        try target.save(to: targetHome.appendingPathComponent("auth.json"))
        try FixtureAccount(user: source.user, remaining: 75).save(to: home.appendingPathComponent("auth.json"))
        try await expectNoSwitch("A current login with refreshed allowance stays active")
        try stoppedTurn()
        try source.save(to: home.appendingPathComponent("auth.json"))
        await model.checkAutomaticSwitch(armedAt: armed)
        try await wait { !model.busy }
        let switchedLogin = try await accounts.readOriginal(home: home)
        try check(lifecycle.quits == 1 && lifecycle.launches == 1 && model.currentSlot == 2 &&
                  switchedLogin.userID == target.user && task.links.map(\.lastPathComponent) == [other.thread, task.thread],
                  "A confirmed quota stop switches once and returns to the original conversation last")
        try check(task.presses == [other.thread, task.thread] && model.notice == "已继续 2 个本地对话。",
                  "Expected background and selected resume, got \(task.presses.map { $0 == task.thread ? "selected" : "background" }), \(model.notice ?? "-")")
        await model.checkAutomaticSwitch(armedAt: armed)
        try check(lifecycle.quits == 1 && !model.busy, "The same interruption never schedules a second switch")
        let files = fm.enumerator(at: root, includingPropertiesForKeys: nil)
        try check(!(files?.allObjects as? [URL] ?? []).contains { $0.lastPathComponent == "unexpected-submission" },
                  "Automatic switching does not submit a turn or queue message")
    }

    private static func sharedSettings() throws {
        let suite = "local.gpt20x.settings-test." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("week", forKey: "quotaPeriod")
        defaults.set(false, forKey: "showResetTime")
        var settings = WorkspaceSettingsPreferences(defaults: defaults)
        try check(!settings.resumeAfterSwitch && settings.apply(.resumeAfterSwitch(true), savingTo: defaults)
                  && WorkspaceSettingsPreferences(defaults: defaults).resumeAfterSwitch,
                  "Desktop control is opt-in and persists across launches")
        try check(settings.quotaPeriod == "week" && !settings.showResetTime && settings.showExpiryDate,
                  "Settings reuse the existing menu app preferences")
        let outgoing = WorkspaceReply(kind: "setPreference", setting: .hideAccountAddresses(true))
        let reply = try JSONDecoder().decode(WorkspaceReply.self, from: JSONEncoder().encode(outgoing))
        guard let change = reply.setting else { throw CheckFailure("Missing preference edit") }
        defaults.set(true, forKey: "currentAccountFirst")
        try check(settings.apply(change, savingTo: defaults), "The workspace edit reaches the original defaults")
        let refreshed = WorkspaceSettingsPreferences(defaults: defaults)
        try check(refreshed.hideAccountAddresses && refreshed.currentAccountFirst && refreshed.quotaPeriod == "week",
                  "A single-field edit preserves updates made by the menu")
        try check(!settings.apply(.quotaPeriod("unrecognized"), savingTo: defaults), "Unknown quota windows are ignored")
    }

    @MainActor
    private static func accountAuthenticator(in directory: URL, accounts: CodexAccounts, home: URL) async throws {
        let store = WorkspaceStore(directory: directory)
        let sourceKeychain = AuthenticatorKeychainFixture()
        let vault = sourceKeychain.vault(service: "local.gpt20x.tests.source-mac")
        let destinationVault = AuthenticatorKeychainFixture().vault(service: "local.gpt20x.tests.destination-mac")
        let owner = ExportOwnerFixture()
        let destinationOwner = ExportOwnerFixture()
        destinationOwner.approve = false
        let model = AppModel(store: store, accounts: accounts, originalHome: home, authenticator: vault,
                             exportOwner: .init { try await owner.verify() })
        let first = FixtureAccount(user: "mfa-first").snapshot()
        let second = FixtureAccount(user: "mfa-second").snapshot()
        model.receivedLogin(first)
        model.receivedLogin(second)
        let initial = try store.load()
        guard let firstID = initial.matchingAccount(for: first), let secondID = initial.matchingAccount(for: second),
              firstID != secondID else { throw CheckFailure("The verification fixtures must be separate registered accounts") }
        func request(_ action: AuthenticatorAction, account: Int, input: String? = nil) async -> WorkspaceAuthenticatorResult {
            await withCheckedContinuation { completion in
                model.handleAuthenticator(.init(id: UUID(), account: account, action: action, input: input)) {
                    completion.resume(returning: $0)
                }
            }
        }
        let seed = "GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ"
        let binding = await request(.bind, account: firstID, input: seed)
        guard let key = try store.load().accounts[firstID]?.authenticatorID else {
            throw CheckFailure("The bound account must retain its Keychain reference")
        }
        defer { try? vault.remove(key.uuidString) }
        let other = await request(.read, account: secondID)
        try check(binding.isBound == true && binding.code?.count == 6 && other.isBound == false && other.code == nil,
                  "Verification codes are scoped to the chosen account")
        model.receivedLogin(FixtureAccount(user: "mfa-first").snapshot())
        try check(try store.load().accounts[firstID]?.authenticatorID == key, "Account refresh preserves the Keychain reference")
        let reopened = AppModel(store: store, accounts: accounts, originalHome: home, authenticator: vault,
                                exportOwner: .init { try await owner.verify() })
        let restored = await withCheckedContinuation { completion in
            reopened.handleAuthenticator(.init(id: UUID(), account: firstID, action: .read)) { completion.resume(returning: $0) }
        }
        try check(restored.isBound == true && restored.code?.count == 6, "A reopened workspace can read the bound code")
        let file = try String(contentsOf: directory.appendingPathComponent("accounts-v2.json"), encoding: .utf8)
        try check(!file.contains(seed), "The setup key is absent from account metadata")
        let password = "workflow encrypted backup"
        func transfer(_ app: AppModel, _ action: VerificationBackupAction, file: Data? = nil,
                      password: String, id: UUID = UUID()) async -> WorkspaceBackupResult {
            await withCheckedContinuation { done in
                app.handleVerificationBackup(.init(id: id, action: action, password: password, file: file)) {
                    done.resume(returning: $0)
                }
            }
        }
        let readsBeforeExport = sourceKeychain.secretReads
        owner.approve = false
        let denial = await transfer(model, .backup, password: password)
        try check(denial.file == nil && denial.error != nil && owner.count == 1 && sourceKeychain.secretReads == readsBeforeExport,
                  "System denial cannot read any authenticator secret or export a file")
        owner.waits = true
        let waiting = Task { await transfer(model, .backup, password: password) }
        try await wait { owner.pending != nil }
        let competing = await transfer(model, .backup, password: password)
        try check(competing.file == nil && competing.error != nil && owner.count == 2 && sourceKeychain.secretReads == readsBeforeExport,
                  "Overlapping exports cannot share a user-presence check")
        model.cancelVerificationExport()
        owner.pending?.resume(returning: true)
        owner.pending = nil
        let stale = await waiting.value
        try check(stale.file == nil && stale.error != nil && sourceKeychain.secretReads == readsBeforeExport,
                  "Closing the workspace invalidates a late approval before secret access")
        owner.waits = false
        owner.approve = true
        let exportedID = UUID()
        let exported = await transfer(model, .backup, password: password, id: exportedID)
        guard let archive = exported.file, exported.error == nil else { throw CheckFailure("Export through the workspace failed") }
        let readsAfterExport = sourceKeychain.secretReads
        let replay = await transfer(model, .backup, password: password, id: exportedID)
        try check(replay.file == nil && replay.error != nil && owner.count == 3 && sourceKeychain.secretReads == readsAfterExport,
                  "A consumed request ID cannot produce a second backup")
        let repeated = await transfer(model, .backup, password: password)
        try check(repeated.file != nil && owner.count == 4 && sourceKeychain.secretReads > readsAfterExport,
                  "Every new export requires a new owner check")
        try check(!destinationVault.has(key.uuidString), "The destination Mac has no access to the source Keychain")
        model.removeAccount(firstID)
        try await wait { (try? store.load())?.pendingAuthenticatorRemovals.isEmpty == true }
        try check(!vault.has(key.uuidString), "Removing the account removes its verifier from the Keychain")
        let removed = await request(.read, account: firstID)
        try check(removed.code == nil && removed.error != nil, "A closed account can no longer request a code")

        let newStore = WorkspaceStore(directory: directory.appendingPathComponent("Reinstall"))
        let clean = AppModel(store: newStore, accounts: accounts, originalHome: home, authenticator: destinationVault,
                             exportOwner: .init { try await destinationOwner.verify() })
        clean.receivedLogin(FixtureAccount(user: "mfa-second").snapshot())
        clean.receivedLogin(FixtureAccount(user: "mfa-first").snapshot())
        let wrong = await transfer(clean, .restore, file: archive, password: "different test password")
        try check(wrong.error != nil && (try newStore.load().accounts.values.allSatisfy { $0.authenticatorID == nil }),
                  "An invalid backup cannot change any account bindings")
        let imported = await transfer(clean, .restore, file: archive, password: password)
        let saved = try newStore.load()
        guard let restoredID = saved.matchingAccount(for: first), let restoredKey = saved.accounts[restoredID]?.authenticatorID else {
            throw CheckFailure("No verification binding after reinstall")
        }
        defer { try? destinationVault.remove(restoredKey.uuidString) }
        try check(restoredID != firstID && restoredKey != key && imported.error == nil && (try destinationVault.has(restoredKey.uuidString)),
                  "Encrypted import restores the original identity under its new account number")
        try check(saved.accounts.values.compactMap(\.authenticatorID).count == 1, "Unmatched accounts receive no Keychain references")

        let freshRoot = directory.appendingPathComponent("BeforeFirstLogin")
        let freshStore = WorkspaceStore(directory: freshRoot)
        let freshProfiles = freshRoot.appendingPathComponent("Profiles")
        try FileManager.default.createDirectory(at: freshProfiles, withIntermediateDirectories: true)
        let freshAccounts = CodexAccounts(baseDirectory: freshProfiles, executable: URL(fileURLWithPath: CommandLine.arguments[0]))
        let fresh = AppModel(store: freshStore, accounts: freshAccounts, originalHome: freshRoot.appendingPathComponent("Home"),
                             authenticator: destinationVault, exportOwner: .init { try await destinationOwner.verify() }) { url in
            guard url.host == "auth.openai.com" else { return false }
            return FileManager.default.createFile(atPath: freshProfiles.appendingPathComponent("accept").path, contents: Data())
        }
        let rejected = await transfer(fresh, .restore, file: archive, password: "different test password")
        try check(rejected.error != nil && (try freshStore.load().accounts.isEmpty), "Wrong password created a local account")
        let fromEmpty = await transfer(fresh, .restore, file: archive, password: password)
        let localOnly = try freshStore.load()
        guard fromEmpty.error == nil, let localID = localOnly.matchingAccount(for: first),
              let local = localOnly.accounts[localID], let localKey = local.authenticatorID else {
            throw CheckFailure("A freshly installed workspace must restore before login")
        }
        defer { try? destinationVault.remove(localKey.uuidString) }
        try check(!local.signedIn && local.browserProfileID == nil && localOnly.profileID(for: localID) == nil &&
                  localOnly.originalSlot == nil && fresh.currentSlot == nil && fresh.selectedSlot == nil &&
                  fresh.workspaceAccounts.map(\.id) == [localID] && fresh.slots.first?.hasAuthorization == false,
                  "New verifier appears in the workspace without inventing a website or desktop session")
        let firstCode = await withCheckedContinuation { completion in
            fresh.handleAuthenticator(.init(id: UUID(), account: localID, action: .read)) { completion.resume(returning: $0) }
        }
        guard let expiry = firstCode.expiresAt else { throw CheckFailure("Restored verifier has no code") }
        try check(firstCode.isBound == true && firstCode.code == (try TOTPConfiguration(input: seed).code(at: expiry.addingTimeInterval(-1)).value),
                  "The restored code is available before signing in")
        try check(!vault.has(localKey.uuidString) && destinationOwner.count == 0,
                  "Cross-Mac import uses only the encrypted file and password in a separate destination Keychain")
        _ = await transfer(fresh, .restore, file: archive, password: password)
        try check(try freshStore.load().accounts.count == 1 && freshStore.load().accounts[localID]?.authenticatorID == localKey,
                  "A second restore preserves the local account and its Keychain reference")
        try FixtureAccount(user: "mfa-first").save(to: freshProfiles.appendingPathComponent("candidate.json"))
        fresh.authorizeAccount(localID, using: .systemDefault)
        try await wait { !fresh.busy }
        let authorized = try freshStore.load()
        try check(authorized.accounts.count == 1 && authorized.accounts[localID]?.signedIn == true &&
                  authorized.profileID(for: localID) != nil && authorized.accounts[localID]?.authenticatorID == localKey,
                  "Official authorization attaches a profile to the same restored account")

        let conflictStore = WorkspaceStore(directory: directory.appendingPathComponent("ConflictingIdentity"))
        let conflict = AppModel(store: conflictStore, accounts: freshAccounts, originalHome: home, authenticator: destinationVault,
                                exportOwner: .init { try await destinationOwner.verify() })
        var differentPerson = first
        differentPerson.userID = "different-user-with-same-email"
        conflict.receivedLogin(differentPerson)
        let currentID = conflict.currentSlot
        let skipped = await transfer(conflict, .restore, file: archive, password: password)
        let afterConflict = try conflictStore.load()
        try check(skipped.error == nil && skipped.message?.contains("1 个账号身份无法唯一匹配") == true &&
                  afterConflict.accounts.count == 1 && afterConflict.accounts.values.first?.authenticatorID == nil &&
                  currentID != nil && conflict.currentSlot == currentID,
                  "A conflicting account never gains another user's verifier or creates a duplicate")
    }

    @MainActor
    private static func checkQuotaInterruption(_ monitor: DesktopTaskContinuation, fixture: FixtureTask,
                                              login: CodexAccountSnapshot, process: DesktopProcess) async throws {
        let now = Date()
        let end = Int(now.timeIntervalSince1970)
        let wrongLogin = FixtureAccount(user: "independent").snapshot()
        func failed(_ code: Any, id: String? = nil) throws {
            try fixture.event("task_complete", id: id ?? fixture.turn, fields: [
                "completed_at": end, "error": ["codex_error_info": code, "message": "usage limit exceeded"]
            ])
        }
        func candidate(_ login: CodexAccountSnapshot, at time: Date = Date()) async -> String? {
            await monitor.quotaInterruptedTask(login: login, process: process, now: time)?.turnID
        }
        let running = await candidate(login)
        try check(running == nil, "A running task cannot trigger a quota interruption")
        try failed("usage_limit_exceeded")
        let exact = await candidate(login)
        let stale = await candidate(login, at: now.addingTimeInterval(301))
        let wrong = await candidate(wrongLogin)
        try check(exact == fixture.turn && stale == nil && wrong == nil, "Require a fresh terminal usage error for the current owner")
        let enabledLater = await monitor.quotaInterruptedTask(login: login, process: process, now: now,
                                                              since: Date(timeIntervalSince1970: Double(end) + 0.1))
        try check(enabledLater == nil, "Enabling recovery after a failure cannot initiate a past switch")
        try check(monitor.selectedLocalThreadID(login: login) == fixture.thread && monitor.selectedLocalThreadID(login: wrongLogin) == nil,
                  "Only return the selected real local conversation for this account")
        let revision = monitor.quotaEventRevision(login: login)
        try check(revision?.threadID == fixture.thread && monitor.quotaEventRevision(login: login) == revision,
                  "An unchanged conversation has a stable quota-check revision")
        let desktop = DesktopSwitchResult(wasRunning: true, bundle: fixture.home.appendingPathComponent("test.app"), process: process)
        let navigation = DesktopTaskContinuation(home: fixture.home) { url, _ in
            let success: Void? = try? fixture.selectRoute(url.lastPathComponent)
            return success != nil
        }
        let unknown = UUID().uuidString.lowercased()
        try fixture.selectRoute(unknown)
        let rejected = await navigation.returnToLocalThread(unknown, login: login, desktop: desktop)
        let returned = await navigation.returnToLocalThread(fixture.thread, login: login, desktop: desktop)
        try check(!rejected && returned && monitor.selectedLocalThreadID(login: login) == fixture.thread,
                  "Only return to known desktop threads and verify the selected route after opening")
        for code: Any in ["rate_limit_exceeded", "other", "internal_server_error", ["http_connection_failed": ["http_status_code": 429]], -32603] {
            try fixture.event("task_started", id: fixture.turn)
            try failed(code)
            let unrelated = await candidate(login)
            try check(unrelated == nil, "RPC, transient rate and unrelated service errors do not qualify")
        }
        try fixture.event("task_started", id: fixture.turn)
        try check(revision != monitor.quotaEventRevision(login: login), "Writing a new turn changes its quota-check revision")
        try fixture.event("turn_aborted", id: fixture.turn, fields: ["reason": "interrupted"])
        try failed("usage_limit_exceeded")
        let cancelled = await candidate(login)
        try check(cancelled == nil, "A late error following manual cancellation is ignored")
        try fixture.event("task_started", id: fixture.turn)
        try fixture.event("turn_aborted", id: fixture.turn, fields: ["turn_id": NSNull(), "reason": "interrupted"])
        try failed("usage_limit_exceeded")
        let anonymousCancel = await candidate(login)
        try check(anonymousCancel == nil, "An older interruption with no turn ID still ends the running turn")
        try fixture.event("task_started", id: fixture.turn)
        try failed("usage_limit_exceeded", id: UUID().uuidString.lowercased())
        let different = await candidate(login)
        try check(different == nil, "An error from another turn cannot qualify")
        try fixture.event("task_started", id: fixture.turn)
    }

    @MainActor
    private static func displayPeriods() throws {
        let now = Date()
        let reset = now.addingTimeInterval(7200)
        var record = AccountRecord(snapshot: FixtureAccount(user: "period").snapshot(at: now))
        record.first = QuotaRecord(remaining: 0, minutes: 10080, resetsAt: reset)
        record.second = QuotaRecord(remaining: 76, minutes: 300, resetsAt: nil)
        let row = AppModel.present(id: 1, record: record, now: now)
        try check(row.quota(for: .automatic) == row.primary, "Automatic keeps the original overview")
        try check(row.quota(for: .week)?.reset == reset && row.quota(for: .week)?.remaining == 0, "Depleted quotas retain their reset time")
        try check(row.quota(for: .fiveHours)?.remaining == 76 && row.quota(for: .month) == nil, "Only show matching windows")
        for days in 28...31 {
            record.second = QuotaRecord(remaining: days, minutes: days * 1440, resetsAt: reset)
            let monthly = AppModel.present(id: 1, record: record, now: now)
            try check(monthly.quota(for: .month)?.remaining == days && monthly.quota(for: .fiveHours) == nil,
                      "Month length does not change the source window")
        }
        record.first?.minutes = nil
        record.second = nil
        let unknown = AppModel.present(id: 1, record: record, now: now)
        try check(unknown.quota(for: .automatic) != nil && unknown.quota(for: .week) == nil, "Unknown duration stays unlabeled")
    }

    private static func quotaSchedule() throws {
        let start = Date(timeIntervalSince1970: 1800000000)
        var record = AccountRecord(snapshot: FixtureAccount(user: "scheduler").snapshot(at: start))
        func interval(open: Bool = true, focused: Bool = true, failure: QuotaRefresh.Failure? = nil) -> TimeInterval {
            QuotaRefresh.nextRead(for: record, panelVisible: open, focused: focused,
                                  failure: failure, lastAttempt: nil).timeIntervalSince(start)
        }
        try check(interval() == 60 && interval(open: false, focused: false) == 900, "Focus speeds up quota checks")
        record.first?.remaining = 3
        try check(interval() == 30, "Low quota gets checked sooner")
        record.first?.resetsAt = start.addingTimeInterval(11)
        try check(interval(open: false) == 13, "A reset wakes the refresh before its background interval")
        record.first?.resetsAt = start
        try check(interval() == 30, "A stale reset timestamp must not cause a polling loop")
        let failure = QuotaRefresh.Failure(after: QuotaRefresh.Failure(after: nil, now: start), now: start)
        try check(interval(failure: failure) == 60, "Transient errors back off independently per account")
    }

    @MainActor
    private static func wait(_ done: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(15)
        while !done() {
            guard ContinuousClock.now < deadline else { throw CheckFailure("Timed out waiting for an account operation") }
            try await Task.sleep(for: .milliseconds(20))
        }
    }
}
