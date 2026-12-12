import CommonCrypto
import CryptoKit
import Darwin
import Foundation

struct TOTPBackupIdentity: Codable, Hashable, Sendable {
    let userID: String?
    let accountID: String?
    let email: String?

    init(userID: String?, accountID: String?, email: String?) {
        func clean(_ field: String?) -> String? {
            let trimmed = field?.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed?.isEmpty == false ? trimmed : nil
        }
        self.userID = clean(userID)
        self.accountID = clean(accountID)
        self.email = clean(email)?.lowercased()
    }

    fileprivate var isValid: Bool {
        (userID != nil || email != nil) && [userID, accountID, email].compactMap { $0 }.allSatisfy {
            !$0.isEmpty && $0.utf8.count <= 1024 && $0.rangeOfCharacter(from: .controlCharacters) == nil
        } && self == Self(userID: userID, accountID: accountID, email: email)
    }

    fileprivate func matches(_ target: Self) -> Bool {
        guard target.isValid else { return false }
        if let accountID, accountID != target.accountID { return false }
        if let userID { return userID == target.userID }
        return email != nil && email == target.email
    }

    fileprivate func sharesPersonIdentifier(with other: Self) -> Bool {
        (userID != nil && userID == other.userID) || (email != nil && email == other.email)
    }
}

struct TOTPBackupTarget: Sendable {
    let identity: TOTPBackupIdentity
    let account: String
}

struct TOTPBackupImportResult: Sendable {
    var imported = 0
    var alreadyBound = 0
    var unmatched = 0
    var failed = 0
    var failureReason: String?
}

enum AuthenticatorBackupError: LocalizedError {
    case weakPassword, empty, invalidIdentity, invalidFile, unsupportedVersion, tooLarge, couldNotUnlock, encryption

    var errorDescription: String? {
        switch self {
        case .weakPassword: "备份密码至少需要 12 个字符。"
        case .empty: "尚无已绑定的验证器可导出。"
        case .invalidIdentity: "无法核对备份中的账号身份。"
        case .invalidFile: "验证器备份格式无效。"
        case .unsupportedVersion: "此版本无法读取这个备份，请更新 Switchly。"
        case .tooLarge: "验证器备份过大。"
        case .couldNotUnlock: "备份密码有误，或文件已损坏。"
        case .encryption: "未能加密验证器备份。"
        }
    }
}

enum AuthenticatorBackup {
    static let minimumPasswordLength = 12
    static let maximumFileBytes = 1_048_576
    fileprivate static let maximumEntries = 1024
    // v1: magic + version + 16-byte salt + AES-GCM combined box (nonce, ciphertext, tag).
    // The fixed v1 KDF uses NFC UTF-8, PBKDF2-HMAC-SHA256, 600,000 iterations and a 256-bit key.
    private static let magic = Data("SWITCHLY-TOTP".utf8)
    private static let version: UInt8 = 1
    private static let saltLength = 16
    private static var headerLength: Int { magic.count + 1 + saltLength }

    fileprivate struct Entry: Codable, Sendable {
        let identity: TOTPBackupIdentity
        let configuration: TOTPConfiguration
    }

    struct Prepared: Sendable {
        fileprivate let entries: [Entry]

        func matches(_ identity: TOTPBackupIdentity) -> Bool {
            entries.contains { $0.identity.matches(identity) }
        }

        func missingIdentities(comparedTo existing: [TOTPBackupIdentity]) -> [TOTPBackupIdentity] {
            let identities = entries.map(\.identity)
            return identities.filter { candidate in
                guard !existing.contains(where: { candidate.sharesPersonIdentifier(with: $0) }) else { return false }
                return !identities.contains { other in
                    guard other != candidate, candidate.sharesPersonIdentifier(with: other) else { return false }
                    // One verified user may have a separate saved entry in each workspace.
                    if let user = candidate.userID, user == other.userID, let workspace = candidate.accountID,
                       let otherWorkspace = other.accountID, workspace != otherWorkspace { return false }
                    return true
                }
            }
        }
    }

    static func validatePassword(_ password: String) throws {
        guard password.trimmingCharacters(in: .whitespacesAndNewlines).count >= minimumPasswordLength else {
            throw AuthenticatorBackupError.weakPassword
        }
        guard password.utf8.count <= 4096 else { throw AuthenticatorBackupError.tooLarge }
    }

    private static func key(for password: String, salt: Data) throws -> SymmetricKey {
        var passwordBytes = Array(password.precomposedStringWithCanonicalMapping.utf8)
        var keyBytes = [UInt8](repeating: 0, count: 32)
        defer {
            passwordBytes.withUnsafeMutableBytes { _ = memset_s($0.baseAddress!, $0.count, 0, $0.count) }
            keyBytes.withUnsafeMutableBytes { _ = memset_s($0.baseAddress!, $0.count, 0, $0.count) }
        }
        let status = passwordBytes.withUnsafeBytes { pass in
            salt.withUnsafeBytes { saltBytes in
                keyBytes.withUnsafeMutableBytes { out in
                    CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2),
                                        pass.bindMemory(to: Int8.self).baseAddress, pass.count,
                                        saltBytes.bindMemory(to: UInt8.self).baseAddress, saltBytes.count,
                                        CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), 600_000,
                                        out.bindMemory(to: UInt8.self).baseAddress, out.count)
                }
            }
        }
        guard status == kCCSuccess else { throw AuthenticatorBackupError.encryption }
        return SymmetricKey(data: keyBytes)
    }

    private static func validate(_ entries: [Entry]) throws {
        guard !entries.isEmpty else { throw AuthenticatorBackupError.invalidFile }
        guard entries.count <= maximumEntries else { throw AuthenticatorBackupError.tooLarge }
        var identities = Set<TOTPBackupIdentity>()
        for entry in entries {
            guard entry.identity.isValid, identities.insert(entry.identity).inserted else {
                throw AuthenticatorBackupError.invalidIdentity
            }
            do { try entry.configuration.validate() }
            catch { throw AuthenticatorBackupError.invalidFile }
        }
    }

    fileprivate static func seal(_ entries: [Entry], password: String) throws -> Data {
        try validate(entries)
        let plaintext = try JSONEncoder().encode(entries)
        guard plaintext.count <= maximumFileBytes - headerLength - 28 else { throw AuthenticatorBackupError.tooLarge }
        let salt = SymmetricKey(size: .bits128).withUnsafeBytes { Data($0) }
        let header = magic + [version] + salt
        let key = try key(for: password, salt: salt)
        let box = try AES.GCM.seal(plaintext, using: key, authenticating: header)
        guard let combined = box.combined else { throw AuthenticatorBackupError.encryption }
        return header + combined
    }

    static func prepareImport(data: Data, password: String) throws -> Prepared {
        try validatePassword(password)
        guard data.count <= maximumFileBytes else { throw AuthenticatorBackupError.tooLarge }
        guard data.count > headerLength + 28, data.starts(with: magic) else { throw AuthenticatorBackupError.invalidFile }
        let versionIndex = data.index(data.startIndex, offsetBy: magic.count)
        guard data[versionIndex] == version else { throw AuthenticatorBackupError.unsupportedVersion }
        let header = data.prefix(headerLength)
        let key = try key(for: password, salt: Data(header.suffix(saltLength)))
        let plaintext: Data
        do {
            let box = try AES.GCM.SealedBox(combined: data.dropFirst(headerLength))
            plaintext = try AES.GCM.open(box, using: key, authenticating: header)
        } catch { throw AuthenticatorBackupError.couldNotUnlock }
        let entries: [Entry]
        do { entries = try JSONDecoder().decode([Entry].self, from: plaintext) }
        catch { throw AuthenticatorBackupError.invalidFile }
        try validate(entries)
        return Prepared(entries: entries)
    }
}

extension AccountAuthenticator {
    func exportBackup(targets: [TOTPBackupTarget], password: String) throws -> (data: Data, count: Int) {
        try AuthenticatorBackup.validatePassword(password)
        var entries: [AuthenticatorBackup.Entry] = []
        for target in targets {
            do {
                let configuration = try configuration(for: target.account)
                entries.append(.init(identity: target.identity, configuration: configuration))
            } catch AuthenticatorError.notBound { continue }
        }
        guard !entries.isEmpty else { throw AuthenticatorBackupError.empty }
        return (try AuthenticatorBackup.seal(entries, password: password), entries.count)
    }

    func importBackup(data: Data, targets: [TOTPBackupTarget], password: String) throws -> TOTPBackupImportResult {
        let prepared = try AuthenticatorBackup.prepareImport(data: data, password: password)
        return try importBackup(prepared: prepared, targets: targets)
    }

    func importBackup(prepared: AuthenticatorBackup.Prepared, targets: [TOTPBackupTarget]) throws -> TOTPBackupImportResult {
        let entries = prepared.entries
        var result = TOTPBackupImportResult()
        let matches = entries.map { entry -> String? in
            let possible = targets.filter { entry.identity.matches($0.identity) }
            return possible.count == 1 ? possible[0].account : nil
        }
        let multiplicities = Dictionary(grouping: matches.compactMap { $0 }, by: { $0 }).mapValues(\.count)
        for (entry, match) in zip(entries, matches) {
            guard let account = match, multiplicities[account] == 1 else {
                result.unmatched += 1
                continue
            }
            do {
                try save(entry.configuration, to: account)
                result.imported += 1
            } catch AuthenticatorError.alreadyBound {
                result.alreadyBound += 1
            } catch {
                result.failed += 1
                if result.failureReason == nil { result.failureReason = error.localizedDescription }
            }
        }
        return result
    }
}
