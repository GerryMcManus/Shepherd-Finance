import Foundation
import Security

enum GmailKeychain {
    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: (Bundle.main.bundleIdentifier ?? "LocalFinanceApp") + ".gmail",
         kSecAttrAccount as String: "read-only",
         kSecUseDataProtectionKeychain as String: true]
    }

    static func load() throws -> GmailGrant? {
        var fields = query
        fields[kSecReturnData as String] = true
        var item: CFTypeRef?
        let status = SecItemCopyMatching(fields as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data else { throw SecurityError.keychain(status) }
        return try JSONDecoder().decode(GmailGrant.self, from: data)
    }

    static func save(_ grant: GmailGrant) throws {
        let fields: [String: Any] = [kSecValueData as String: try JSONEncoder().encode(grant),
                                     kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        var status = SecItemUpdate(query as CFDictionary, fields as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query.merging(fields) { _, new in new } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw SecurityError.keychain(status) }
    }

    static func remove() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw SecurityError.keychain(status) }
    }
}
