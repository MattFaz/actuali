import Foundation
import Testing
@testable import Actuali

struct AppTabTests {
    /// Tags are fixed by the `-initialTab` launch argument and by the tab
    /// selections in MainTabView and NotificationRouter. They do not
    /// follow the position of the tabs in the tab bar. 2 is the + and 4 is More.
    @Test func tabTagsAreStable() {
        #expect(AppTab.accounts.tabTag == 0)
        #expect(AppTab.budget.tabTag == 1)
        #expect(AppTab.reports.tabTag == 3)
        #expect(AppTab.bills.tabTag == 5)
        #expect(AppTab.schedules.tabTag == 6)
    }

    /// Dutch and Brazilian Portuguese use one word for accounts and bills.
    @Test(arguments: ["en", "de", "es", "fr", "it", "nl", "pt-BR"])
    func everyPageHasItsOwnLabel(language: String) throws {
        let bundle = try #require(Bundle(identifier: "com.mfazz.ActualiOS"))
        let labels = AppTab.allCases.map { $0.label(locale: Locale(identifier: language), bundle: bundle) }
        #expect(Set(labels).count == AppTab.allCases.count)
    }

    // MARK: - Tab bar

    @Test func barKeepsTodaysTabsUntilChanged() {
        #expect(AppTab.bar(from: nil) == [.budget, .accounts, .reports])
    }

    @Test func barKeepsStoredPagesInOrder() {
        #expect(AppTab.bar(from: "bills,budget") == [.bills, .budget])
    }

    @Test func barDropsUnknownAndRepeatedPages() {
        #expect(AppTab.bar(from: "bills,home,bills,accounts") == [.bills, .accounts])
    }

    @Test func barFallsBackWhenNothingStoredIsUsable() {
        #expect(AppTab.bar(from: "") == AppTab.defaultBar)
        #expect(AppTab.bar(from: "home") == AppTab.defaultBar)
    }

    @Test func barHoldsAtMostFourPages() {
        #expect(AppTab.bar(from: "schedules,bills,reports,accounts,budget") == [.schedules, .bills, .reports, .accounts])
    }

    @Test func openPageInTheBarChangesNothing() {
        #expect(AppTab.shown([.budget, .bills], selected: AppTab.bills.tabTag) == [.budget, .bills])
    }

    @Test func moreAndAddChangeNothing() {
        #expect(AppTab.shown([.budget, .bills], selected: 4) == [.budget, .bills])
        #expect(AppTab.shown([.budget, .bills], selected: 2) == [.budget, .bills])
    }

    @Test func openPageOutsideTheBarJoinsIt() {
        #expect(AppTab.shown([.budget, .bills], selected: AppTab.accounts.tabTag) == [.budget, .bills, .accounts])
    }

    @Test func openPageOutsideAFullBarTakesTheLastPlace() {
        #expect(AppTab.shown([.budget, .accounts, .bills, .schedules], selected: AppTab.reports.tabTag)
            == [.budget, .accounts, .bills, .reports])
    }

    // MARK: - Start page

    /// Add used to be a tab, and therefore a Start Page choice. Someone who
    /// picked it has "addTransaction" stored and now opens on Accounts.
    @Test func removedAddTransactionStartPageOpensAccounts() {
        #expect(AppTab(rawValue: "addTransaction") == nil)
        #expect(AppTab.start(from: "addTransaction") == .accounts)
    }

    @Test func startResolvesDefaultWhenUnset() {
        #expect(AppTab.start(from: nil) == .accounts)
    }

    @Test func startResolvesDefaultForUnknownValue() {
        #expect(AppTab.start(from: "settings") == .accounts)
        #expect(AppTab.start(from: "") == .accounts)
    }

    @Test func startResolvesPersistedRawValues() {
        for tab in AppTab.allCases {
            #expect(AppTab.start(from: tab.rawValue) == tab)
        }
    }

    @Test func startPageOutsideTheBarGivesWayToTheFirstTab() {
        #expect(AppTab.accounts.start(in: [.budget, .accounts]) == .accounts)
        #expect(AppTab.accounts.start(in: [.bills, .budget]) == .bills)
    }
}
