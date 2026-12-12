import CryptoKit
import Foundation
import Security

struct AuthenticatorCode: Equatable, Sendable {
    let value: String
    let expiresAt: Date
}

enum AuthenticatorError: LocalizedError {
    case invalidKey, invalidLink, unsupportedParameters, alreadyBound, notBound, invalidTime, damagedItem
    case keychain(OSStatus)

    var errorDescription: String? {
        switch self {
        case .invalidKey: "请输入验证器的设置密钥或 otpauth 设置链接。"
        case .invalidLink: "验证器设置链接无效。"
        case .unsupportedParameters: "此链接需要其他类型的验证器。"
        case .alreadyBound: "此账号已绑定验证器。"
        case .notBound: "此账号尚未绑定验证器。"
        case .invalidTime: "请核对 Mac 的日期与时间。"
        case .damagedItem: "验证器数据无法读取。请重新绑定。"
        case .keychain(errSecUserCanceled): "已取消钥匙串访问。"
        case .keychain(errSecAuthFailed), .keychain(errSecInteractionNotAllowed): "请解锁钥匙串并允许 Switchly 访问此验证器。"
        case .keychain(let status): "钥匙串操作失败（\(status)）。"
        }
    }
}

struct TOTPConfiguration: Codable, Sendable {
    enum Algorithm: String, Codable, Sendable { case sha1 = "SHA1", sha256 = "SHA256", sha512 = "SHA512" }

    private let secret: Data
    private let algorithm: Algorithm
    private let digits: Int
    private let period: UInt32

    init(input: String) throws {
        let input = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard input.lowercased().hasPrefix("otpauth:") else {
            secret = try Self.decodeBase32(input)
            algorithm = .sha1
            digits = 6
            period = 30
            return
        }
        guard let url = URLComponents(string: input), url.scheme?.lowercased() == "otpauth",
              url.user == nil, url.password == nil, url.port == nil, url.fragment == nil,
              url.path.count > 1 else { throw AuthenticatorError.invalidLink }
        guard url.host?.lowercased() == "totp" else { throw AuthenticatorError.unsupportedParameters }
        var parameters: [String: String] = [:]
        for item in url.queryItems ?? [] {
            let name = item.name.lowercased()
            guard ["secret", "algorithm", "digits", "period", "counter"].contains(name) else { continue }
            guard let value = item.value, !value.isEmpty, parameters.updateValue(value, forKey: name) == nil else {
                throw AuthenticatorError.invalidLink
            }
        }
        guard let key = parameters["secret"] else { throw AuthenticatorError.invalidLink }
        guard parameters["counter"] == nil,
              let algorithm = Algorithm(rawValue: (parameters["algorithm"] ?? "SHA1").uppercased()),
              let digits = Int(parameters["digits"] ?? "6"), digits == 6 || digits == 8,
              let period = UInt32(parameters["period"] ?? "30"), period > 0 else {
            throw AuthenticatorError.unsupportedParameters
        }
        self.secret = try Self.decodeBase32(key)
        self.algorithm = algorithm
        self.digits = digits
        self.period = period
    }

    private static func decodeBase32(_ text: String) throws -> Data {
        var decoded = Data()
        var buffer = 0, bits = 0, symbols = 0, padding = 0
        for byte in text.utf8 {
            let number: Int
            switch byte {
            case 65...90: number = Int(byte - 65)
            case 97...122: number = Int(byte - 97)
            case 50...55: number = Int(byte - 50) + 26
            case 9, 10, 13, 32: continue
            case 61: padding += 1; continue
            default: throw AuthenticatorError.invalidKey
            }
            guard padding == 0 else { throw AuthenticatorError.invalidKey }
            symbols += 1
            buffer = (buffer << 5) | number
            bits += 5
            if bits >= 8 {
                bits -= 8
                decoded.append(UInt8(buffer >> bits))
                buffer &= (1 << bits) - 1
            }
        }
        let expectedPadding = (8 - symbols % 8) % 8
        guard !decoded.isEmpty, bits < 5, buffer == 0, padding == 0 || padding == expectedPadding else {
            throw AuthenticatorError.invalidKey
        }
        return decoded
    }

    func validate() throws {
        guard !secret.isEmpty, (digits == 6 || digits == 8), period > 0 else { throw AuthenticatorError.damagedItem }
    }

    func code(at date: Date) throws -> AuthenticatorCode {
        try validate()
        let step = floor(date.timeIntervalSince1970 / Double(period))
        guard step.isFinite, step >= 0, step < Double(UInt64.max) else { throw AuthenticatorError.invalidTime }
        var counter = UInt64(step).bigEndian
        let message = withUnsafeBytes(of: &counter) { Data($0) }
        let key = SymmetricKey(data: secret)
        let digest: [UInt8]
        switch algorithm {
        case .sha1: digest = Array(HMAC<Insecure.SHA1>.authenticationCode(for: message, using: key))
        case .sha256: digest = Array(HMAC<SHA256>.authenticationCode(for: message, using: key))
        case .sha512: digest = Array(HMAC<SHA512>.authenticationCode(for: message, using: key))
        }
        let offset = Int(digest[digest.count - 1] & 0x0f)
        let truncated = digest[offset..<offset + 4].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) } & 0x7fff_ffff
        let decimal = String(truncated % (digits == 6 ? 1_000_000 : 100_000_000))
        return AuthenticatorCode(value: String(repeating: "0", count: digits - decimal.count) + decimal,
                                 expiresAt: Date(timeIntervalSince1970: (step + 1) * Double(period)))
    }
}

struct AccountAuthenticator: Sendable {
    struct KeychainOperations: Sendable {
        var copy: @Sendable (CFDictionary, UnsafeMutablePointer<CFTypeRef?>?) -> OSStatus = { SecItemCopyMatching($0, $1) }
        var add: @Sendable (CFDictionary) -> OSStatus = { SecItemAdd($0, nil) }
        var delete: @Sendable (CFDictionary) -> OSStatus = { SecItemDelete($0) }
    }

    let service: String
    private let keychain: KeychainOperations

    init(service: String = "local.gpt20x.switcher.account-totp.v1", keychain: KeychainOperations = .init()) {
        self.service = service
        self.keychain = keychain
    }

    private func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account,
         kSecUseDataProtectionKeychain as String: false,
         kSecAttrSynchronizable as String: false]
    }

    func has(_ account: String) throws -> Bool {
        let status = keychain.copy(query(account) as CFDictionary, nil)
        if status == errSecItemNotFound { return false }
        guard status == errSecSuccess else { throw AuthenticatorError.keychain(status) }
        return true
    }

    func bind(_ input: String, to account: String) throws {
        try save(TOTPConfiguration(input: input), to: account)
    }

    func save(_ config: TOTPConfiguration, to account: String) throws {
        try config.validate()
        var item = query(account)
        item[kSecAttrLabel as String] = "Switchly 验证器"
        item[kSecValueData as String] = try JSONEncoder().encode(config)
        let status = keychain.add(item as CFDictionary)
        if status == errSecDuplicateItem { throw AuthenticatorError.alreadyBound }
        guard status == errSecSuccess else { throw AuthenticatorError.keychain(status) }
    }

    func code(for account: String, at date: Date = .now) throws -> AuthenticatorCode {
        try configuration(for: account).code(at: date)
    }

    func configuration(for account: String) throws -> TOTPConfiguration {
        var request = query(account)
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var value: CFTypeRef?
        let status = keychain.copy(request as CFDictionary, &value)
        if status == errSecItemNotFound { throw AuthenticatorError.notBound }
        guard status == errSecSuccess else { throw AuthenticatorError.keychain(status) }
        guard let data = value as? Data, let config = try? JSONDecoder().decode(TOTPConfiguration.self, from: data)
        else { throw AuthenticatorError.damagedItem }
        try config.validate()
        return config
    }

    func remove(_ account: String) throws {
        let status = keychain.delete(query(account) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw AuthenticatorError.keychain(status) }
    }
}
