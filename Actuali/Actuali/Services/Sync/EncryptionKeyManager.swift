// Actuali/Actuali/Services/Sync/EncryptionKeyManager.swift

import CryptoKit
import Foundation

/// Server response from POST /user-get-key.
struct ServerKeyInfo: Codable, Sendable {
    let id: String
    let salt: String
    let test: String? // JSON string {value, meta:{keyId,algorithm,iv,authTag}}, or nil for legacy keys
}

/// The `kdf` object in a key's test message, read like upstream's
/// `parseKeyDerivation` (loot-core/src/server/encryption/kdf.ts). A missing or
/// null object never gets here: it is a legacy key.
struct KeyDerivation: Decodable {
    static let legacyIterations = 10000

    /// nil when this version can't derive the key.
    let iterations: Int?

    private struct Stored: Decodable { let algorithm: String; let iterations: Int }

    init(from decoder: Decoder) {
        // The settings come from the server, so bound them: never weaker than
        // the legacy count, and never so large that it hangs the app.
        guard let stored = try? Stored(from: decoder), stored.algorithm == "pbkdf2-sha512",
              (Self.legacyIterations...10_000_000).contains(stored.iterations) else {
            iterations = nil
            return
        }
        iterations = stored.iterations
    }
}

/// A validated, in-memory encryption key for a budget.
struct LoadedKey: Equatable, Sendable {
    let keyId: String
    let key: SymmetricKey
}

enum EncryptionKeyError: LocalizedError {
    case invalidPassword
    case unsupportedLegacyKey
    case unsupportedKey
    case malformedTestMessage

    var errorDescription: String? {
        switch self {
        case .invalidPassword: String(localized: "Incorrect encryption password.")
        case .unsupportedLegacyKey: String(localized: "This budget uses an old encryption format that isn't supported.")
        case .unsupportedKey: String(localized: "This version of Actuali doesn't support this budget's encryption key. Update the app and try again.")
        case .malformedTestMessage: String(localized: "The server returned an unreadable encryption key test.")
        }
    }
}

/// Derives, validates, persists, and retrieves a budget's E2EE key.
/// Persists the derived key (never the password) in the Keychain, keyed by fileId.
enum EncryptionKeyManager {
    private struct StoredKey: Codable { let keyId: String; let base64Key: String }
    private struct TestMessage: Decodable {
        let value: String
        let meta: Meta
        let kdf: KeyDerivation?
        struct Meta: Codable { let keyId: String; let algorithm: String; let iv: String; let authTag: String }
    }

    private static let keychainKeyPrefix = "encryptKey."

    private static func keychainKey(fileId: String) -> String {
        keychainKeyPrefix + fileId
    }

    /// Derive the key from the password + server salt and validate it against the test message.
    /// `@concurrent`: a high iteration count takes seconds to derive.
    @concurrent
    static func deriveAndValidate(password: String, keyInfo: ServerKeyInfo) async throws -> LoadedKey {
        guard let testJSON = keyInfo.test else { throw EncryptionKeyError.unsupportedLegacyKey }
        guard let testData = testJSON.data(using: .utf8),
              let test = try? JSONDecoder().decode(TestMessage.self, from: testData),
              let ciphertext = Data(base64Encoded: test.value) else {
            throw EncryptionKeyError.malformedTestMessage
        }

        guard let iterations = test.kdf == nil ? KeyDerivation.legacyIterations : test.kdf?.iterations else {
            throw EncryptionKeyError.unsupportedKey
        }

        // CRITICAL: salt is the UTF-8 bytes of the base64 salt string (matches Actual's Buffer.from(salt)).
        let key = SyncEncryption.deriveKey(password: password, salt: Data(keyInfo.salt.utf8), iterations: iterations)

        do {
            _ = try SyncEncryption.decrypt(
                ciphertext: ciphertext,
                ivBase64: test.meta.iv,
                authTagBase64: test.meta.authTag,
                using: key
            )
        } catch {
            throw EncryptionKeyError.invalidPassword
        }
        return LoadedKey(keyId: keyInfo.id, key: key)
    }

    static func store(_ loaded: LoadedKey, fileId: String) throws {
        let stored = StoredKey(keyId: loaded.keyId, base64Key: loaded.key.withUnsafeBytes { Data($0).base64EncodedString() })
        let json = try String(data: JSONEncoder().encode(stored), encoding: .utf8)!
        try Keychain.set(json, for: keychainKey(fileId: fileId))
    }

    static func load(fileId: String) -> LoadedKey? {
        guard let json = Keychain.get(for: keychainKey(fileId: fileId)),
              let data = json.data(using: .utf8),
              let stored = try? JSONDecoder().decode(StoredKey.self, from: data),
              let keyData = Data(base64Encoded: stored.base64Key) else {
            return nil
        }
        return LoadedKey(keyId: stored.keyId, key: SymmetricKey(data: keyData))
    }

    static func remove(fileId: String) throws {
        try Keychain.remove(for: keychainKey(fileId: fileId))
    }

    /// Forget every budget's key, for when no budget on this device can
    /// still be using one.
    static func removeAll() {
        Keychain.removeAll(withPrefix: keychainKeyPrefix)
    }
}
