import Darwin
import Foundation

@main enum LocalSwitchChecks {
    struct TestError: Error {}

    static func require(_ value: @autoclosure () throws -> Bool) throws {
        if try !value() { throw TestError() }
    }

    static func file(_ value: String, at url: URL) throws {
        try Data(value.utf8).write(to: url, options: .atomic)
        guard chmod(url.path, 0o600) == 0 else { throw TestError() }
    }

    static func fixture() throws {
        let directory = URL(fileURLWithPath: ProcessInfo.processInfo.environment["CODEX_HOME"]!)
        let auth = directory.appendingPathComponent("auth.json")
        while let line = readLine() {
            let request = try JSONSerialization.jsonObject(with: Data(line.utf8)) as! [String:Any]
            guard let id = request["id"] as? Int else { continue }
            let response: [String:Any]
            switch request["method"] as? String {
            case "initialize": response = ["codexHome":directory.path]
            case "config/read":
                let keyring = FileManager.default.fileExists(atPath: directory.appendingPathComponent("keyring").path)
                response = ["config":["cli_auth_credentials_store":keyring ? "keyring" : "file"], "layers":[["name":["type":"user"]]]]
            case "configRequirements/read":
                let managed = FileManager.default.fileExists(atPath: directory.appendingPathComponent("managed").path)
                response = ["requirements":managed ? ["requiredModelProvider":"fixture"] as Any : NSNull()]
            case "account/read":
                if let bytes = FileManager.default.contents(atPath: auth.path) {
                    // This executable only receives synthetic account identifiers in the fixture.
                    let user = String(decoding: bytes, as: UTF8.self).split(separator:"-").first.map(String.init)!
                    response = user == "api" ? ["account":["type":"apiKey"]] :
                        ["account":["type":"chatgpt", "email":user + "@example.invalid", "planType":"plus"],
                         "userId":user, "workspaceRouting":["chatgptAccountId":"workspace-" + user]]
                } else { response = ["requiresOpenaiAuth":true, "account":NSNull()] }
            case "account/rateLimits/read":
                if FileManager.default.fileExists(atPath: directory.appendingPathComponent("expired").path) {
                    var output = try JSONSerialization.data(withJSONObject: ["id":id, "error":["code":401,"message":"unauthorized"]])
                    output.append(10)
                    try FileHandle.standardOutput.write(contentsOf: output)
                    continue
                }
                response = ["rateLimits":["primary":["usedPercent":10]]]
            case "accountSession/list": response = ["sessions":[]]
            default: throw TestError()
            }
            var payload = try JSONSerialization.data(withJSONObject: ["id":id, "result":response])
            payload.append(10)
            try FileHandle.standardOutput.write(contentsOf: payload)
        }
    }

    @MainActor
    static func main() async throws {
        if CommandLine.arguments.dropFirst().first == "app-server" { try fixture(); return }
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("local-switch-" + UUID().uuidString, isDirectory: true)
        let original = root.appendingPathComponent("original", isDirectory: true)
        try fm.createDirectory(at: original, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let profileRoot = root.appendingPathComponent("Profiles")
        let accounts = CodexAccounts(baseDirectory: profileRoot, executable: URL(fileURLWithPath: CommandLine.arguments[0]))
        let profile = try accounts.home(for: 9)
        let backup = root.appendingPathComponent("SwitchRecovery")
        let auth = original.appendingPathComponent("auth.json")
        let targetFile = profile.appendingPathComponent("auth.json")
        try file("alice-initial", at: auth)
        try file("bob-initial", at: targetFile)
        let before = try await accounts.readOriginal(home: original)
        let after = try await accounts.read(slot: 9)
        let target = AccountRecord(snapshot: after)
        func prepare(_ expected: CodexAccountSnapshot) async throws -> LocalAccountSwitch {
            try await LocalAccountSwitch.prepare(accounts: accounts, originalHome: original, targetProfile: 9,
                    target: target, expectedOriginal: expected, backupDirectory: backup)
        }
        func rejected(_ work: () async throws -> Void) async throws {
            do { try await work() } catch { return }
            throw TestError()
        }
        let saved = try await accounts.captureOriginalProfile(home: original, expected: before)
        let aliceID = try saved.commit()
        let savedFile = try accounts.home(for: aliceID).appendingPathComponent("auth.json")
        try require(Data(contentsOf: savedFile) == Data("alice-initial".utf8))
        try file("alice-rotated", at: auth)
        try await accounts.refreshSavedProfile(aliceID, fromOriginal: original, expected: before)
        try require(Data(contentsOf: savedFile) == Data("alice-rotated".utf8))
        await Task.yield()
        let transaction = try await prepare(before)
        try await rejected { _ = try await prepare(before) }
        try await transaction.activate()
        let verified = try await transaction.verify()
        try require(verified.userID == "bob")
        let expired = original.appendingPathComponent("expired")
        try file("fixture", at: expired)
        try await rejected { _ = try await transaction.verify() }
        try fm.removeItem(at: expired)
        try await transaction.rollback()
        try require(Data(contentsOf: auth) == Data("alice-rotated".utf8))
        transaction.finish()
        try require(!fm.fileExists(atPath: backup.path))

        // Preflight and rollback must not overwrite a concurrent login or refreshed file.
        let changed = try await prepare(before)
        try file("alice-newer", at: auth)
        try await rejected { try await changed.activate() }
        try require(Data(contentsOf: auth) == Data("alice-newer".utf8))
        changed.finish()
        let conflicting = try await prepare(before)
        try await conflicting.activate()
        try file("bob-newer", at: auth)
        try await rejected { try await conflicting.rollback() }
        try require(Data(contentsOf: auth) == Data("bob-newer".utf8))
        try require(fm.fileExists(atPath: backup.appendingPathComponent("original-auth.json").path))
        try fm.removeItem(at: backup) // test-only acknowledgement of simulated recovery
        try await rejected { _ = try await prepare(before) }

        try file("alice-test", at: auth)
        for marker in ["keyring","managed"] {
            let path = original.appendingPathComponent(marker)
            try file("test", at: path)
            try await rejected { _ = try await prepare(before) }
            try fm.removeItem(at: path)
        }
        guard chmod(auth.path, 0o644) == 0 else { throw TestError() }
        try await rejected { _ = try await prepare(before) }
        guard chmod(auth.path, 0o600) == 0 else { throw TestError() }
        try file("api", at: auth)
        try await rejected { _ = try await prepare(before) }
        let alternate = root.appendingPathComponent("alternate")
        try file("alice-test", at: alternate)
        try fm.removeItem(at: auth)
        try fm.createSymbolicLink(at: auth, withDestinationURL: alternate)
        try await rejected { _ = try await prepare(before) }
        try require(Data(contentsOf: alternate) == Data("alice-test".utf8))
        try fm.removeItem(at: auth)

        let loggedOut = try await accounts.readOriginal(home: original)
        let firstLogin = try await prepare(loggedOut)
        try await firstLogin.activate()
        let new = try await firstLogin.verify()
        try require(new.signedIn && new.userID == "bob")
        try await firstLogin.rollback()
        try require(!fm.fileExists(atPath: auth.path))
        firstLogin.finish()
        let collision = try await prepare(loggedOut)
        try file("carol", at: auth)
        try await rejected { try await collision.activate() }
        try require(Data(contentsOf: auth) == Data("carol".utf8))
        collision.finish()
        print("Local switch checks passed: staged identity, refresh, activation, backup, rollback, file protection, concurrent changes and signed-out login.")
    }
}
