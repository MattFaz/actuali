import Foundation
import Testing
@testable import Actuali

/// The client certificate survives a relaunch, and removing it removes the
/// stored copy, so a removed certificate is not presented after a restart.
@Suite(.serialized)
@MainActor
struct BudgetStoreClientCertificateTests {
    @Test func failedKeychainChangesLeaveTheActiveCertificateAlone() throws {
        let store = BudgetStore.previewInstance()
        let certificate = try ClientCertificateFixture.certificate()
        let fail: @MainActor (ClientCertificate?) throws -> Void = { _ in throw CocoaError(.fileWriteUnknown) }

        #expect(throws: CocoaError.self) { try store.setClientCertificate(certificate, persist: fail) }
        #expect(store.clientCertificate == nil)

        try store.setClientCertificate(certificate) { _ in }
        #expect(throws: CocoaError.self) { try store.setClientCertificate(nil, persist: fail) }
        #expect(store.clientCertificate == certificate)
    }

    @Test func certificateIsRestoredAfterARelaunchAndRemovedWithIt() throws {
        let saved = Keychain.get(for: "clientCertificate")
        defer {
            if let saved {
                try? Keychain.set(saved, for: "clientCertificate")
            } else {
                try? Keychain.remove(for: "clientCertificate")
            }
        }
        let certificate = try ClientCertificateFixture.certificate()
        let store = BudgetStore.previewInstance()

        try store.setClientCertificate(certificate)
        #expect(BudgetStore.previewInstanceLoadingPersistedPreferencesForTesting().clientCertificate == certificate)

        try store.setClientCertificate(nil)
        #expect(BudgetStore.previewInstanceLoadingPersistedPreferencesForTesting().clientCertificate == nil)
    }
}
