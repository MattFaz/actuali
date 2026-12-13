import Foundation
import Testing
@testable import Actuali

/// The client certificate survives a relaunch, and removing it removes the
/// stored copy, so a removed certificate is not presented after a restart.
@Suite(.serialized)
@MainActor
struct BudgetStoreClientCertificateTests {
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

        store.clientCertificate = certificate
        #expect(BudgetStore.previewInstanceLoadingPersistedPreferencesForTesting().clientCertificate == certificate)

        store.clientCertificate = nil
        #expect(BudgetStore.previewInstanceLoadingPersistedPreferencesForTesting().clientCertificate == nil)
    }
}
