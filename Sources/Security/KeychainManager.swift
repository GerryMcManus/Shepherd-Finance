import Foundation
import LocalAuthentication
import Security

enum SecurityError: LocalizedError { case authenticationFailed, keychain(OSStatus), missingDatabaseKey; var errorDescription: String? { switch self { case .authenticationFailed: "Authentication failed"; case .keychain(let code): "Keychain error \(code)"; case .missingDatabaseKey: "The database exists but its Keychain key is missing." } } }

final class KeychainManager: Sendable {
    static let shared = KeychainManager(); private let service = "LocalFinanceApp.databaseKey"
    func authenticate() async throws {
        let context = LAContext(); var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else { throw SecurityError.authenticationFailed }
        guard try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Unlock your financial data") else { throw SecurityError.authenticationFailed }
    }
    func databasePassphrase(createIfMissing: Bool = true) throws -> Data {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecReturnData as String: true]
        var result: CFTypeRef?; let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecSuccess, let data = result as? Data { return data }
        if status != errSecItemNotFound { throw SecurityError.keychain(status) }
        guard createIfMissing else { throw SecurityError.missingDatabaseKey }
        var key = Data(count: 32)
        let randomStatus = key.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 32, $0.baseAddress!) }
        guard randomStatus == errSecSuccess else { throw SecurityError.keychain(randomStatus) }
        try storeNewKey(key)
        return key
    }
    func storeNewKey(_ key: Data) throws {
        guard key.count == 32 else { throw BackupError.invalid }
        var accessError: Unmanaged<CFError>?
        guard let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, .userPresence, &accessError) else {
            throw SecurityError.authenticationFailed
        }
        let add: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecValueData as String: key, kSecAttrAccessControl as String: access]
        let addStatus = SecItemAdd(add as CFDictionary, nil); guard addStatus == errSecSuccess else { throw SecurityError.keychain(addStatus) }
    }
}
