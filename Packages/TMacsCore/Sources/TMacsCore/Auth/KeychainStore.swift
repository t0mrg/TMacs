import Foundation
import Security

/// Remembers ssh passwords and passphrases in the user's login Keychain (only when the user opts in).
public struct KeychainStore: Sendable {
    public let service: String
    public init(service: String = "TMacs ssh") { self.service = service }

    private func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }

    public func secret(for account: String) -> String? {
        var q = query(account)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    @discardableResult
    public func set(_ secret: String, for account: String) -> Bool {
        remove(account)
        var q = query(account)
        q[kSecValueData as String] = Data(secret.utf8)
        return SecItemAdd(q as CFDictionary, nil) == errSecSuccess
    }

    public func remove(_ account: String) {
        SecItemDelete(query(account) as CFDictionary)
    }
}
