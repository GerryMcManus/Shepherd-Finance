import Foundation
import CryptoKit
import CommonCrypto
import Security

enum BackupError: LocalizedError { case invalid, weakPassword, derivation; var errorDescription: String? { switch self { case .invalid: "Backup is invalid or the password is incorrect."; case .weakPassword: "Use a backup password of at least 16 characters."; case .derivation: "Could not derive a backup key." } } }
enum KeyBackup {
    private struct Envelope: Codable { let version: Int; let rounds: Int; let salt: Data; let sealed: Data }
    private static let rounds = 600_000
    static func encrypt(_ key: Data, password: String) throws -> Data {
        guard password.count >= 16 else { throw BackupError.weakPassword }
        var salt = Data(count: 16); let status = salt.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 16, $0.baseAddress!) }; guard status == errSecSuccess else { throw SecurityError.keychain(status) }
        let derived = try derive(password, salt: salt, rounds: rounds)
        let sealed = try AES.GCM.seal(key, using: derived, authenticating: Data("LocalFinanceApp key backup v1".utf8))
        guard let combined = sealed.combined else { throw BackupError.invalid }
        return try JSONEncoder().encode(Envelope(version: 1, rounds: rounds, salt: salt, sealed: combined))
    }
    static func decrypt(_ data: Data, password: String) throws -> Data {
        do {
            guard !password.isEmpty else { throw BackupError.invalid }
            let envelope = try JSONDecoder().decode(Envelope.self, from: data)
            guard envelope.version == 1, envelope.rounds == rounds, envelope.salt.count == 16, envelope.sealed.count == 60 else { throw BackupError.invalid }
            let key = try derive(password, salt: envelope.salt, rounds: envelope.rounds)
            return try AES.GCM.open(AES.GCM.SealedBox(combined: envelope.sealed), using: key, authenticating: Data("LocalFinanceApp key backup v1".utf8))
        } catch { throw BackupError.invalid }
    }
    private static func derive(_ password: String, salt: Data, rounds: Int) throws -> SymmetricKey {
        let passwordData = Data(password.utf8); var result = Data(count: 32)
        let status = result.withUnsafeMutableBytes { output in salt.withUnsafeBytes { saltBytes in passwordData.withUnsafeBytes { bytes in
            CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), bytes.baseAddress!.assumingMemoryBound(to: Int8.self), passwordData.count, saltBytes.baseAddress!.assumingMemoryBound(to: UInt8.self), salt.count, CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), UInt32(rounds), output.baseAddress!.assumingMemoryBound(to: UInt8.self), 32)
        } } }
        guard status == kCCSuccess else { throw BackupError.derivation }; return SymmetricKey(data: result)
    }
}
