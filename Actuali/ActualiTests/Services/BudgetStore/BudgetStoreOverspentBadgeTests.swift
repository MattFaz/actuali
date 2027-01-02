import Foundation
import Testing
@testable import Actuali

/// The Budget tab badge count must respect the "Overspent Badge" display
/// setting: the real overspent count when enabled, always 0 when disabled.
@MainActor
struct BudgetStoreOverspentBadgeTests {
    private func makeMonth(availables: [Int]) -> BudgetMonth {
        BudgetMonth(
            month: "2026-07",
            categoryBudgets: availables.enumerated().map { index, available in
                CategoryBudget(
                    month: "2026-07",
                    categoryId: "cat\(index)",
                    categoryName: "Category \(index)",
                    groupId: "g1",
                    groupName: "Everyday",
                    groupSortOrder: 0,
                    categorySortOrder: 0,
                    budgeted: 10000,
                    spent: 10000 - available,
                    available: available,
                    carryover: 0
                )
            }
        )
    }

    @Test func badgeCountsOverspentWhenEnabled() {
        let store = BudgetStore.previewInstance()
        store.showOverspentBadge = true
        store.currentBudgetMonth = makeMonth(availables: [-100, 500, -1])
        #expect(store.overspentBadgeCount == 2)
    }

    @Test func badgeSkipsCategoriesThatRoundToZeroWithDecimalsHidden() {
        let store = BudgetStore.previewInstance()
        let hidden = store.hideDecimalPlaces
        defer { store.hideDecimalPlaces = hidden }
        store.showOverspentBadge = true
        store.currentBudgetMonth = makeMonth(availables: [-100, -50, -47])

        store.hideDecimalPlaces = false
        #expect(store.overspentBadgeCount == 3)
        store.hideDecimalPlaces = true
        #expect(store.overspentBadgeCount == 2)
    }

    @Test func badgeIsZeroWhenDisabled() {
        let store = BudgetStore.previewInstance()
        store.showOverspentBadge = false
        store.currentBudgetMonth = makeMonth(availables: [-100, 500, -1])
        #expect(store.overspentBadgeCount == 0)
    }

    @Test func badgeIsZeroWithoutLoadedMonth() {
        let store = BudgetStore.previewInstance()
        store.showOverspentBadge = true
        store.currentBudgetMonth = nil
        #expect(store.overspentBadgeCount == 0)
    }

    /// The spoken value and the badge read the same count. This keeps the
    /// wiring covered after BudgetTabBadgeUITests was removed: XCUITest cannot
    /// read the tab badge.
    @Test func badgeValueMatchesTheStoreCount() {
        let store = BudgetStore.previewInstance()
        store.showOverspentBadge = true
        store.currentBudgetMonth = makeMonth(availables: [-100, -250])

        #expect(store.overspentBadgeCount == 2)
        #expect(MainTabView.overspentBadgeValue(count: store.overspentBadgeCount)
            == MainTabView.overspentBadgeValue(count: 2))
    }

    @Test func settingDefaultsToOn() {
        UserDefaults.standard.removeObject(forKey: "showOverspentBadge")
        let store = BudgetStore.previewInstance()
        #expect(store.showOverspentBadge)
    }
}
