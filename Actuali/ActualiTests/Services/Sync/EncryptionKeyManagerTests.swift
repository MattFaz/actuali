import CryptoKit
import Foundation
import Testing
@testable import Actuali

struct EncryptionKeyManagerTests {
    private struct Fixture: Codable {
        let password: String
        let wrongPassword: String
        let salt: String
        let keyId: String
        let derivedKeyBase64: String
        let test: String
    }

    private func loadFixture(_ name: String = "encryption-key-fixture") throws -> Fixture {
        let url = Bundle(for: BundleToken.self).url(forResource: name, withExtension: "json")!
        return try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: url))
    }

    private final class BundleToken {}

    /// The fixture's key info with a `kdf` value added to its test message.
    private func keyInfo(_ fx: Fixture, kdf: String) -> ServerKeyInfo {
        ServerKeyInfo(id: fx.keyId, salt: fx.salt, test: "\(fx.test.dropLast()),\"kdf\":\(kdf)}")
    }

    @Test func derivesKeyMatchingActualConvention() throws {
        let fx = try loadFixture()
        let key = SyncEncryption.deriveKey(password: fx.password, salt: Data(fx.salt.utf8), iterations: 10000)
        let derived = key.withUnsafeBytes { Data($0).base64EncodedString() }
        #expect(derived == fx.derivedKeyBase64) // locks in the UTF-8-salt convention vs Actual
    }

    @Test func validatesCorrectPassword() async throws {
        let fx = try loadFixture()
        let info = ServerKeyInfo(id: fx.keyId, salt: fx.salt, test: fx.test)
        let loaded = try await EncryptionKeyManager.deriveAndValidate(password: fx.password, keyInfo: info)
        #expect(loaded.keyId == fx.keyId)
    }

    @Test func rejectsWrongPassword() async throws {
        let fx = try loadFixture()
        let info = ServerKeyInfo(id: fx.keyId, salt: fx.salt, test: fx.test)
        await #expect(throws: EncryptionKeyError.invalidPassword) {
            try await EncryptionKeyManager.deriveAndValidate(password: fx.wrongPassword, keyInfo: info)
        }
    }

    /// Actual 27.1.0 stores 220,000 iterations with the key (GH #1069).
    @Test func validatesAKeyThatStoresItsDerivationSettings() async throws {
        let fx = try loadFixture("encryption-key-fixture-220000")
        let info = ServerKeyInfo(id: fx.keyId, salt: fx.salt, test: fx.test)
        let loaded = try await EncryptionKeyManager.deriveAndValidate(password: fx.password, keyInfo: info)
        #expect(loaded.key.withUnsafeBytes { Data($0).base64EncodedString() } == fx.derivedKeyBase64)
    }

    @Test func rejectsAWrongPasswordForAKeyWithDerivationSettings() async throws {
        let fx = try loadFixture("encryption-key-fixture-220000")
        let info = ServerKeyInfo(id: fx.keyId, salt: fx.salt, test: fx.test)
        await #expect(throws: EncryptionKeyError.invalidPassword) {
            try await EncryptionKeyManager.deriveAndValidate(password: fx.wrongPassword, keyInfo: info)
        }
    }

    /// The legacy fixture has no `kdf` at all; a null one means the same, and
    /// so does spelling out the legacy settings (the lower bound).
    @Test(arguments: ["null", #"{"algorithm":"pbkdf2-sha512","iterations":10000}"#])
    func derivesALegacyKey(kdf: String) async throws {
        let fx = try loadFixture()
        let loaded = try await EncryptionKeyManager.deriveAndValidate(password: fx.password, keyInfo: keyInfo(fx, kdf: kdf))
        #expect(loaded.keyId == fx.keyId)
    }

    /// Decoded rather than derived: 10,000,000 iterations takes seconds.
    @Test func acceptsTheLargestIterationCount() throws {
        let kdf = try JSONDecoder().decode(
            KeyDerivation.self, from: Data(#"{"algorithm":"pbkdf2-sha512","iterations":10000000}"#.utf8)
        )
        #expect(kdf.iterations == 10_000_000)
    }

    @Test(arguments: [
        #"{"algorithm":"pbkdf2-sha512","iterations":9999}"#,
        #"{"algorithm":"pbkdf2-sha512","iterations":10000001}"#,
        #"{"algorithm":"pbkdf2-sha512","iterations":1e9}"#,
        #"{"algorithm":"pbkdf2-sha512","iterations":-220000}"#,
        #"{"algorithm":"pbkdf2-sha512","iterations":220000.5}"#,
        #"{"algorithm":"pbkdf2-sha512","iterations":"220000"}"#,
        #"{"algorithm":"pbkdf2-sha512"}"#,
        #"{"algorithm":"argon2id","iterations":220000}"#,
        #"{"iterations":220000}"#,
        #""pbkdf2-sha512""#,
    ])
    func rejectsUnsupportedDerivationSettings(kdf: String) async throws {
        let fx = try loadFixture()
        await #expect(throws: EncryptionKeyError.unsupportedKey) {
            try await EncryptionKeyManager.deriveAndValidate(password: fx.password, keyInfo: keyInfo(fx, kdf: kdf))
        }
    }

    /// The server can ask for seconds of derivation, which must not freeze the
    /// password sheet.
    @MainActor @Test func derivationLeavesTheMainActorFree() async throws {
        let fx = try loadFixture("encryption-key-fixture-220000")
        let info = ServerKeyInfo(id: fx.keyId, salt: fx.salt, test: fx.test)
        var mainActorRan = false
        Task { mainActorRan = true }
        _ = try await EncryptionKeyManager.deriveAndValidate(password: fx.password, keyInfo: info)
        #expect(mainActorRan)
    }

    @Test func rejectsLegacyNilTest() async throws {
        let fx = try loadFixture()
        let info = ServerKeyInfo(id: fx.keyId, salt: fx.salt, test: nil)
        await #expect(throws: EncryptionKeyError.unsupportedLegacyKey) {
            try await EncryptionKeyManager.deriveAndValidate(password: fx.password, keyInfo: info)
        }
    }

    @Test func keychainRoundTrip() throws {
        let fileId = "test-file-\(UUID().uuidString)"
        let loaded = LoadedKey(keyId: "kid", key: SymmetricKey(size: .bits256))
        try EncryptionKeyManager.store(loaded, fileId: fileId)
        let fetched = EncryptionKeyManager.load(fileId: fileId)
        #expect(fetched == loaded)
        try EncryptionKeyManager.remove(fileId: fileId)
        #expect(EncryptionKeyManager.load(fileId: fileId) == nil)
    }
}
