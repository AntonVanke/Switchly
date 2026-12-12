import Foundation

@main
enum AuthenticatorChecks {
    private struct Failure: Error { let scenario: String }

    private static func expect(_ condition: @autoclosure () throws -> Bool, _ scenario: String) throws {
        guard try condition() else { throw Failure(scenario: scenario) }
    }

    static func main() throws {
        let seed = "GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ"
        let seeds = [seed, seed + "GEZDGNBVGY3TQOJQGEZA====",
                     seed + seed + seed + "GEZDGNA="]
        let algorithms = ["SHA1", "SHA256", "SHA512"]
        let times: [TimeInterval] = [59, 1111111109, 1111111111, 1234567890, 2000000000, 20000000000]
        let expected = [
            ["94287082", "07081804", "14050471", "89005924", "69279037", "65353130"],
            ["46119246", "68084774", "67062674", "91819424", "90698825", "77737706"],
            ["90693936", "25091201", "99943326", "93441116", "38618901", "47863826"]
        ]
        for i in algorithms.indices {
            let uri = "otpauth://totp/Example:sample?issuer=Example&secret=\(seeds[i])&algorithm=\(algorithms[i])&digits=8"
            let config = try TOTPConfiguration(input: uri)
            for (offset, time) in times.enumerated() {
                let code = try config.code(at: Date(timeIntervalSince1970: time))
                try expect(code.value == expected[i][offset], "RFC 6238 vector")
                try expect(code.expiresAt.timeIntervalSince1970 == (floor(time / 30) + 1) * 30, "Window expiry")
            }
        }

        let sampleTime = Date(timeIntervalSince1970: 59)
        let standard = try TOTPConfiguration(input: seed.lowercased())
        let grouped = try TOTPConfiguration(input: seed.prefix(8) + "  " + seed.dropFirst(8))
        let standardCode = try standard.code(at: sampleTime)
        try expect(standardCode.value == "287082" && standardCode.expiresAt.timeIntervalSince1970 == 60, "Manual setup")
        try expect(grouped.code(at: sampleTime) == standardCode, "Grouped base32")
        let custom = try TOTPConfiguration(input: "otpauth://totp/Example?secret=\(seed)&period=60")
        try expect(custom.code(at: Date(timeIntervalSince1970: 60)).value == standardCode.value, "Custom period rollover")
        let invalidInputs = ["", "123456", "!!!", "AB", "A====", "M===Y", "MY===", "otpauth://totp/Empty",
                             "otpauth://hotp/Example?secret=\(seed)&counter=1",
                             "otpauth://totp/u?secret=\(seed)&period=0", "otpauth://totp/u?secret=\(seed)&digits=7",
                             "otpauth://totp/u?secret=\(seed)&algorithm=MD5",
                             "otpauth://totp/u?secret=\(seed)&secret=\(seed)",
                             "otpauth://totp/u?secret=\(seed)&counter=0"]
        for input in invalidInputs {
            do { _ = try TOTPConfiguration(input: input); throw Failure(scenario: "Invalid configuration accepted") }
            catch is AuthenticatorError {}
        }

        let vault = AuthenticatorKeychainFixture().vault(service: "local.gpt20x.tests.account-totp." + UUID().uuidString)
        defer { try? vault.remove("one"); try? vault.remove("two") }
        try expect(!vault.has("one"), "Fresh service")
        try vault.bind(seed, to: "one")
        try expect(vault.has("one") && !vault.has("two"), "Per-account binding")
        do { try vault.bind("MZXW6===", to: "one"); throw Failure(scenario: "Overwrote a binding") }
        catch AuthenticatorError.alreadyBound {}
        try expect(vault.code(for: "one", at: sampleTime) == standardCode, "Keychain round trip")
        try vault.bind("MZXW6===", to: "two")
        try vault.remove("one")
        try vault.remove("one")
        try expect(!vault.has("one") && vault.has("two"), "Isolated and idempotent removal")
        do { _ = try vault.code(for: "one"); throw Failure(scenario: "Removed binding still accessible") }
        catch AuthenticatorError.notBound {}
        try vault.remove("two")
        try backupChecks(seed: seed, sampleTime: sampleTime)
        print("Authenticator checks passed: RFC vectors, setup formats, rollover and isolated Keychain operations.")
    }
    private static func backupChecks(seed: String, sampleTime: Date) throws {
        let vault = AuthenticatorKeychainFixture().vault(service: "local.gpt20x.tests.encrypted-backup." + UUID().uuidString)
        let accounts = ["oldOne", "oldTwo", "unset", "newOne", "newTwo", "other", "sample"]
        defer { for account in accounts { try? vault.remove(account) } }
        func target(_ key: String, _ user: String?, _ workspace: String?, _ email: String?) -> TOTPBackupTarget {
            .init(identity: .init(userID: user, accountID: workspace, email: email), account: key)
        }
        let originalOne = target("oldOne", "provider-user-one", "workspace-one", "One@Example.COM")
        let originalTwo = target("oldTwo", nil, nil, " Two@Example.com ")
        let unbound = target("unset", "unset-user", nil, nil)
        let first = target("newOne", "provider-user-one", "workspace-one", "renamed@example.com")
        let second = target("newTwo", "provider-user-two", nil, "two@example.com")
        let other = target("other", "other-user", "workspace-one", originalOne.identity.email)
        let password = "public test backup password"
        try vault.bind(seed, to: originalOne.account)
        try vault.bind("MZXW6===", to: originalTwo.account)
        let targets = [originalOne, originalTwo, unbound]
        let exported = try vault.exportBackup(targets: targets, password: password)
        let another = try vault.exportBackup(targets: targets, password: password)
        try expect(exported.count == 2 && exported.data != another.data, "Fresh salt and nonce for each export")
        for marker in [seed, "12345678901234567890", password, "one@example.com", "workspace-one", "provider-user-one"] {
            try expect(exported.data.range(of: Data(marker.utf8)) == nil, "Backup exposes plaintext")
        }
        do { _ = try vault.exportBackup(targets: targets, password: "short"); throw Failure(scenario: "Weak password accepted") }
        catch AuthenticatorBackupError.weakPassword {}
        do { _ = try vault.exportBackup(targets: [unbound], password: password); throw Failure(scenario: "Empty export accepted") }
        catch AuthenticatorBackupError.empty {}
        let originalCode = try vault.code(for: originalOne.account, at: sampleTime)
        try vault.remove(originalOne.account)
        try vault.remove(originalTwo.account)
        var tampered = exported.data
        tampered[tampered.endIndex - 1] ^= 1
        for (file, pw) in [(tampered, password), (exported.data, "another public test password")] {
            do {
                _ = try AuthenticatorBackup.prepareImport(data: file, password: pw)
                throw Failure(scenario: "Unauthenticated backup accepted")
            } catch AuthenticatorBackupError.couldNotUnlock {}
        }
        let oversized = Data(repeating: 0, count: AuthenticatorBackup.maximumFileBytes + 1)
        do {
            _ = try vault.importBackup(data: oversized, targets: [first], password: password)
            throw Failure(scenario: "Oversized backup accepted")
        } catch AuthenticatorBackupError.tooLarge {}
        let wrongWorkspace = target("newOne", first.identity.userID, "other-workspace", originalOne.identity.email)
        let ambiguous = target("other", first.identity.userID, first.identity.accountID, nil)
        let prepared = try AuthenticatorBackup.prepareImport(data: exported.data, password: password)
        let candidates = [first, second, other, wrongWorkspace].filter { prepared.matches($0.identity) }
        try expect(candidates.map(\.account) == [first.account, second.account], "Only matched identities request new references")
        try expect(!vault.has(first.account) && !vault.has(second.account), "Preparation wrote to the Keychain")
        for badTargets in [[other, wrongWorkspace], [first, ambiguous]] {
            let r = try vault.importBackup(data: exported.data, targets: badTargets, password: password)
            try expect(r.imported == 0 && r.unmatched == 2 && r.failed == 0, "Wrong or ambiguous account accepted")
        }
        try expect(!vault.has(first.account) && !vault.has(second.account) && !vault.has(other.account), "Unexpected partial import")
        var r = try vault.importBackup(prepared: prepared, targets: [first, other])
        try expect(r.imported == 1 && r.unmatched == 1 && r.failed == 0, "Reinstalled account matching")
        try expect(vault.code(for: first.account, at: sampleTime) == originalCode, "Restored code differs")
        try vault.remove(first.account)
        try vault.bind("MZXW6===", to: first.account)
        let existing = try vault.code(for: first.account, at: sampleTime)
        r = try vault.importBackup(data: exported.data, targets: [first, second, other], password: password)
        try expect(r.imported == 1 && r.alreadyBound == 1 && r.unmatched == 0 && r.failed == 0, "No-clobber restore")
        try expect(vault.code(for: first.account, at: sampleTime) == existing, "Existing binding changed")
        r = try vault.importBackup(data: exported.data, targets: [first, second], password: password)
        try expect(r.imported == 0 && r.alreadyBound == 2, "Restore retry is not idempotent")

        // These v1 files were produced independently with Node's PBKDF2 and AES-GCM.
        let sample = target("sample", "standard-user", "standard-workspace", nil)
        let invalid = Data(base64Encoded: "U1dJVENITFktVE9UUAEBAQEBAQEBAQEBAQEBAQEBAwMDAwMDAwMDAwMD2YO2TLwQ914Crk2M2WpAPTDZJ55yfpomywyKunNBP/Iz0DIQxmA3AvHJII9i3fCoDerOpk8ulYDAol8ss7xGCdMYqGddrB7xSbDskkUdqpqFeNBoc6DzHbqSUqUdpYabNud7CL2UDkYV03BC7fitTpvHgPxEI/WIebRu8Ebp3X9ltZFW44D+W5W5gLlEnziHHhw94Fl4GyxI58mlcCVSbbieo7xE2icli3Ouqe+W/PkjrnNE/YSB/yIjtDjAY8WcRmtHnO8BwBUfp4xM6Lpe35ySmyi4C4x8Ir545BWvogkSrySKS1ah1ps1lFsyA3uygcH7wfCS65tiL7Uw7P1KBHbeW8EHb1LWMB+lM8lKYZJBapU2IjLblr8WAqWRQg9Ci0w6O+XIaEC+9+mYqdCujGbvPX/3Hwa5gopAQf4h/wnWHEI=")!
        do {
            _ = try vault.importBackup(data: invalid, targets: [sample], password: password)
            throw Failure(scenario: "Imported a backup with invalid TOTP settings")
        } catch AuthenticatorBackupError.invalidFile {}
        try expect(!vault.has(sample.account), "Import wrote before validating the entire file")
        let interoperable = Data(base64Encoded: "U1dJVENITFktVE9UUAEBAQEBAQEBAQEBAQEBAQEBAgICAgICAgICAgICaaflYdVxORY1BTXoLKwD7BMZs1o9J3mhfAnvda76w/oPfG5+eX/5TK4pK3oeamLq9MuDeNnD6cRT5GB1Kctzs3cwWVcuE00oH7m48esswo/Q9D6GbRzx5xE15ta56frQ9arzUMUKCqTXaEwe9EdkkYENM7sLf0xxn8Prabpt1ZHGceFow8IVRy7fhNzm45dHhZFOPJVtbG29XA9JnJ+lyvIRiZo6MXDuaQjGaG9Xj9x07nsrztm8pzC7W/1yCg==")!
        r = try vault.importBackup(data: interoperable, targets: [sample], password: password)
        try expect(r.imported == 1 && r.failed == 0, "Cross-implementation AES-GCM/PBKDF2 import")
        try expect(vault.code(for: sample.account, at: sampleTime) == originalCode, "Reference file decoded wrong settings")
        print("Encrypted backup checks passed: password, tamper, cross-implementation, identity, full-file validation and restore retry.")
    }

}
