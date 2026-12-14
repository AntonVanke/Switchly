import Darwin
import Foundation

// Only fixture bytes under a temporary directory. No client, subprocess or transport.
private struct LocalProfiles: SwitchAccountStore {
    let profile: URL
    func hasProfile(for slot: Int) -> Bool { slot == 1 }
    func home(for slot: Int) throws -> URL { profile }

    static func login(_ user: String) -> CodexAccountSnapshot {
        CodexAccountSnapshot(email: user + "@example.invalid", plan: nil, primary: nil, secondary: nil,
                             fetchedAt: .now, signedIn: true, ordinaryUsageAllowed: nil, quotaError: nil,
                             accountID: "team", userID: user)
    }

    func fileStoreAccount(home: URL, purpose: CodexAccounts.FileRead) async throws -> CodexAccountSnapshot {
        let file = home.appendingPathComponent("auth.json")
        guard FileManager.default.fileExists(atPath: file.path) else { return .signedOut() }
        switch try String(contentsOf: file, encoding: .utf8) {
        case "leftover", "changed-leftover": return .signedOut()
        case "revoked":
            guard purpose == .switchSource else { throw CodexAccountError.signInRequired }
            var expired = CodexAccountSnapshot.signedOut()
            expired.requiresReauthorization = true
            return expired
        case "network": throw CodexAccountError.network
        case "keyring": throw CodexAccountError.unsupportedFileSwitch
        case "rejected":
            var target = Self.login("target")
            target.requiresReauthorization = purpose == .verifyLogin
            return target
        case let user: return Self.login(user)
        }
    }
}

@main enum LoggedOutSwitchChecks {
    static func write(_ value: String?, _ file: URL) throws {
        if let value {
            try Data(value.utf8).write(to: file, options: .atomic)
            precondition(chmod(file.path, 0o600) == 0)
        } else if FileManager.default.fileExists(atPath: file.path) {
            try FileManager.default.removeItem(at: file)
        }
    }

    @MainActor static func main() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let source = root.appendingPathComponent("source")
        let profile = root.appendingPathComponent("profile")
        let backup = root.appendingPathComponent("recovery")
        try fm.createDirectory(at: source, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        try fm.createDirectory(at: profile, withIntermediateDirectories: true)
        let original = source.appendingPathComponent("auth.json")
        let target = profile.appendingPathComponent("auth.json")
        let store = LocalProfiles(profile: profile)
        let wanted = AccountRecord(snapshot: LocalProfiles.login("target"))
        func prepare(_ origin: CodexAccountSnapshot) async throws -> LocalAccountSwitch {
            try await LocalAccountSwitch.prepare(accounts: store, originalHome: source, targetProfile: 1,
                target: wanted, expectedOriginal: origin, backupDirectory: backup)
        }
        var expired = LocalProfiles.login("old")
        expired.requiresReauthorization = true
        var partial = expired
        partial.accountID = nil
        var revoked = CodexAccountSnapshot.signedOut()
        revoked.requiresReauthorization = true
        try write("target", target)
        let cases: [(String?, CodexAccountSnapshot)] = [
            (nil, .signedOut()), ("leftover", .signedOut()), ("revoked", revoked),
            ("old", expired), ("old", partial), ("leftover", expired), ("old", LocalProfiles.login("old"))
        ]
        for (prior, observed) in cases {
            try write(prior, original)
            let txn = try await prepare(observed)
            let bytes = prior.map { Data($0.utf8) }
            precondition(fm.contents(atPath: backup.appendingPathComponent("original-auth.json").path) == bytes)
            try await txn.activate()
            let verified = try await txn.verify()
            precondition(verified.userID == "target")
            try await txn.rollback()
            txn.finish()
            precondition(fm.contents(atPath: original.path) == bytes && !fm.fileExists(atPath: backup.path))
        }

        try write("leftover", original)
        let stale = try await prepare(.signedOut())
        try write("changed-leftover", original)
        do { try await stale.activate(); fatalError("overwrote concurrent edit") }
        catch LocalSwitchError.changedFile {}
        stale.finish()
        precondition(fm.contents(atPath: original.path) == Data("changed-leftover".utf8))
        try write("other", original)
        do { _ = try await prepare(.signedOut()); fatalError("replaced new login") }
        catch LocalSwitchError.loginChanged {}
        do { _ = try await prepare(expired); fatalError("ignored different identity") }
        catch LocalSwitchError.mismatchedLogin {}
        try write("network", original)
        do { _ = try await prepare(.signedOut()); fatalError("treated network failure as logout") }
        catch CodexAccountError.network {}
        try write("keyring", original)
        do { _ = try await prepare(.signedOut()); fatalError("ignored store policy") }
        catch CodexAccountError.unsupportedFileSwitch {}
        try write("leftover", original)
        try write("other", target)
        do { _ = try await prepare(.signedOut()); fatalError("accepted different target") }
        catch LocalSwitchError.mismatchedLogin {}
        try write("revoked", target)
        do { _ = try await prepare(.signedOut()); fatalError("accepted revoked target") }
        catch CodexAccountError.signInRequired {}
        try write("rejected", target)
        let invalid = try await prepare(.signedOut())
        try await invalid.activate()
        do { _ = try await invalid.verify(); fatalError("accepted expired target") }
        catch CodexAccountError.signInRequired {}
        try await invalid.rollback()
        invalid.finish()
        precondition(fm.contents(atPath: original.path) == Data("leftover".utf8))
        print("Offline login switch checks passed.")
    }
}
