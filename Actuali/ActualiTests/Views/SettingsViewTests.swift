import Foundation
import Testing
@testable import Actuali

struct SettingsViewTests {
    @Test @MainActor func sectionsAreSortedAndRulesAreConditional() {
        #expect(SettingsView.preferencesItems.map(\.title) == [
            "AI Assistant", "Display", "Notifications", "Privacy", "Transactions & Automation",
        ])
        #expect(SettingsView.manageItems(budgetId: nil).map(\.title) == [
            "Bank Sync", "Bills & Calendar", "History", "Scheduled Transactions", "Tags",
        ])
        #expect(SettingsView.manageItems(budgetId: "demo").map(\.title) == [
            "Bank Sync", "Bills & Calendar", "History", "Rules", "Scheduled Transactions", "Smart Inbox", "Tags",
        ])
        #expect(SettingsView.informationItems.map(\.title) == ["Support & Diagnostic"])
    }

    @Test func informationLinkOpensPrivacyPolicy() {
        let items = SettingsView.informationLinkItems

        #expect(items.map(\.title) == ["Privacy Policy"])
        #expect(items.first?.url.absoluteString == "https://actuali.mfazz.com/privacy")
    }

    @Test @MainActor func shortcutSectionListsSharedWalletShortcut() {
        let items = SettingsView.shortcutItems

        #expect(items.map(\.title) == ["Log Wallet Payments Automatically"])
        #expect(items.first?.url.absoluteString == "https://www.icloud.com/shortcuts/48afadc0957a44fa9eaee51ca76ab0d6")
    }

    @Test func titlesSortCaseInsensitively() {
        let titles = ["Banana", "apple"]

        #expect(titles.sorted(by: SettingsView.titlePrecedes) == ["apple", "Banana"])
    }
}
