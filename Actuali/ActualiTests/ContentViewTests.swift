import Foundation
import Testing
@testable import Actuali

struct ContentViewTests {
    @Test func tabForDeepLinkMapsKnownRoutes() {
        #expect(ContentView.tab(forDeepLink: URL(string: "actuali://add-transaction")!) == StartTab.addTransaction.tabTag)
        #expect(ContentView.tab(forDeepLink: URL(string: "actuali://budget")!) == StartTab.budget.tabTag)
        #expect(ContentView.tab(forDeepLink: URL(string: "actuali://accounts")!) == StartTab.accounts.tabTag)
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
}
