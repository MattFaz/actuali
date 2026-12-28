import Foundation
import Testing
@testable import Actuali

struct ContentViewTests {
    @Test func tabForDeepLinkMapsKnownRoutes() {
        #expect(ContentView.tab(forDeepLink: URL(string: "actuali://budget")!) == StartTab.budget.tabTag)
        #expect(ContentView.tab(forDeepLink: URL(string: "actuali://accounts")!) == StartTab.accounts.tabTag)
    }

    /// Add is a sheet now, not a tab, so its link has no tab to select.
    @Test func addTransactionDeepLinkOpensTheSheetInsteadOfATab() {
        let url = URL(string: "actuali://add-transaction")!
        #expect(ContentView.tab(forDeepLink: url) == nil)
        #expect(ContentView.opensAddTransaction(deepLink: url))
        #expect(!ContentView.opensAddTransaction(deepLink: URL(string: "actuali://budget")!))
        #expect(!ContentView.opensAddTransaction(deepLink: URL(string: "https://example.com")!))
    }

    @Test func tabForDeepLinkReturnsNilForUnknownRoute() {
        #expect(ContentView.tab(forDeepLink: URL(string: "actuali://unknown")!) == nil)
        #expect(ContentView.tab(forDeepLink: URL(string: "https://example.com")!) == nil)
    }

    /// Without the scheme in Info.plist, iOS only delivers these links from
    /// Actuali's own widgets, never from Safari, Shortcuts or notifications (#919).
    @Test func infoPlistRegistersActualiURLScheme() {
        let types = Bundle.main.object(forInfoDictionaryKey: "CFBundleURLTypes") as? [[String: Any]] ?? []
        let schemes = types.flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] }
        #expect(schemes.contains("actuali"))
    }

    @Test func isStatementPDFRecognizesPDFFileURLsOnly() {
        #expect(ContentView.isStatementPDF(url: URL(fileURLWithPath: "/tmp/statement.pdf")))
        #expect(ContentView.isStatementPDF(url: URL(fileURLWithPath: "/tmp/STATEMENT.PDF")))
        #expect(!ContentView.isStatementPDF(url: URL(fileURLWithPath: "/tmp/statement.csv")))
        #expect(!ContentView.isStatementPDF(url: URL(string: "https://example.com/statement.pdf")!))
        #expect(!ContentView.isStatementPDF(url: URL(string: "actuali://accounts")!))
    }

    @Test func infoPlistRegistersPDFDocumentType() {
        let docTypes = Bundle.main.object(forInfoDictionaryKey: "CFBundleDocumentTypes") as? [[String: Any]] ?? []
        let contentTypes = docTypes.flatMap { $0["LSItemContentTypes"] as? [String] ?? [] }
        #expect(contentTypes.contains("com.adobe.pdf"))
        let openInPlace = Bundle.main.object(forInfoDictionaryKey: "LSSupportsOpeningDocumentsInPlace") as? Bool
        #expect(openInPlace == false)
    }
}
