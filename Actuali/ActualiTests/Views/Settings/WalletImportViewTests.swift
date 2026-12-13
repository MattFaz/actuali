import Testing
@testable import Actuali

struct WalletImportViewTests {
    #if targetEnvironment(simulator)
    @MainActor @Test func unsupportedSheetsBuildWithoutWallet() {
        #expect(!WalletImportView.isSupported)
        _ = WalletImportView().body
        _ = WalletImportView(preselectedAccountId: "account").body
    }
    #endif
}
