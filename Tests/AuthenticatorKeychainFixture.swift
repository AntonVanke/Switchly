import Foundation
import Security

final class AuthenticatorKeychainFixture: @unchecked Sendable {
    private struct Item: Hashable {
        let service: String
        let account: String

        init?(_ query: [String: Any]) {
            guard let service = query[kSecAttrService as String] as? String,
                  let account = query[kSecAttrAccount as String] as? String else { return nil }
            self.service = service
            self.account = account
        }
    }

    private let lock = NSLock()
    private var items: [Item: Data] = [:]
    private var reads = 0
    var secretReads: Int { lock.withLock { reads } }

    func vault(service: String) -> AccountAuthenticator {
        let operations = AccountAuthenticator.KeychainOperations(copy: { [self] raw, result in
            let query = raw as NSDictionary as? [String: Any] ?? [:]
            guard let item = Item(query) else { return errSecParam }
            return lock.withLock {
                guard let bytes = items[item] else { return errSecItemNotFound }
                if query[kSecReturnData as String] as? Bool == true {
                    reads += 1
                    result?.pointee = bytes as CFData
                }
                return errSecSuccess
            }
        }, add: { [self] raw in
            let query = raw as NSDictionary as? [String: Any] ?? [:]
            guard let item = Item(query), let bytes = query[kSecValueData as String] as? Data else { return errSecParam }
            return lock.withLock {
                guard items[item] == nil else { return errSecDuplicateItem }
                items[item] = bytes
                return errSecSuccess
            }
        }, delete: { [self] raw in
            let query = raw as NSDictionary as? [String: Any] ?? [:]
            guard let item = Item(query) else { return errSecParam }
            return lock.withLock { items.removeValue(forKey: item) == nil ? errSecItemNotFound : errSecSuccess }
        })
        return AccountAuthenticator(service: service, keychain: operations)
    }
}
