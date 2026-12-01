import Foundation
import Testing
@testable import Actuali

/// The Budget tab's layout preference must default to Clean, restore Compact,
/// and keep Compact-only options independent from shared Budget preferences.
@MainActor
@Suite(.serialized)
struct BudgetStoreDisplayStyleTests {
    private let styleKey = "budgetDisplayStyle"
    private let compactOptionKeys = [
        "showCompactBudgetOverview",
        "showCompactSpentColumn",
    ]

    private func withSavedDefaults(for keys: [String], _ body: () -> Void) {
        let savedValues = keys.reduce(into: [String: Any]()) { savedValues, key in
            savedValues[key] = UserDefaults.standard.object(forKey: key)
        }
        keys.forEach(UserDefaults.standard.removeObject(forKey:))
        defer {
            for key in keys {
                if let savedValue = savedValues[key] {
                    UserDefaults.standard.set(savedValue, forKey: key)
                } else {
                    UserDefaults.standard.removeObject(forKey: key)
                }
            }
        }
        body()
    }

    @Test func defaultsToClean() {
        withSavedDefaults(for: [styleKey]) {
            #expect(BudgetStore.previewInstance().budgetDisplayStyle == .clean)
        }
    }

    @Test func onlyCleanAndCompactAreSupported() {
        #expect(Set(BudgetDisplayStyle.allCases.map(\.rawValue)) == ["clean", "compact"])
    }

    @Test func detailedPreferenceMigratesToCompact() {
        #expect(BudgetDisplayStyle.resolved(from: "detailed") == .compact)
    }

    @Test func supportedAndMissingPreferencesResolve() {
        #expect(BudgetDisplayStyle.resolved(from: "clean") == .clean)
        #expect(BudgetDisplayStyle.resolved(from: "compact") == .compact)
        #expect(BudgetDisplayStyle.resolved(from: nil) == .clean)
        #expect(BudgetDisplayStyle.resolved(from: "unknown") == .clean)
    }

    @Test func selectionPersistsToUserDefaults() {
        withSavedDefaults(for: [styleKey]) {
            let store = BudgetStore.previewInstance()
            store.budgetDisplayStyle = .compact
            #expect(UserDefaults.standard.string(forKey: styleKey) == "compact")
            store.budgetDisplayStyle = .clean
            #expect(UserDefaults.standard.string(forKey: styleKey) == "clean")
        }
    }

    /// GH #452: the compact Spent column defaults on, and turning it off
    /// persists. `previewInstance()` reads no UserDefaults (see
    /// BudgetStoreAmountEntryPreferenceTests), so the restore-from-defaults
    /// read half stays covered by the shared property default.
    @Test func compactOptionsAndSharedProgressPreferencePersist() {
        let existingStyleKeys = [
            "showBudgetProgressBars",
            "showGroupTotals",
            "hideZeroBudgetCategories",
        ]
        withSavedDefaults(for: compactOptionKeys + existingStyleKeys) {
            UserDefaults.standard.set(true, forKey: "showGroupTotals")
            UserDefaults.standard.set(true, forKey: "hideZeroBudgetCategories")

            let store = BudgetStore.previewInstance()
            #expect(store.showCompactBudgetOverview)
            #expect(store.showCompactSpentColumn)
            #expect(store.showBudgetProgressBars)

            store.showCompactBudgetOverview = false
            store.showCompactSpentColumn = true
            store.showBudgetProgressBars = false

            #expect(UserDefaults.standard.object(forKey: compactOptionKeys[0]) as? Bool == false)
            #expect(UserDefaults.standard.object(forKey: compactOptionKeys[1]) as? Bool == true)
            #expect(UserDefaults.standard.object(forKey: existingStyleKeys[0]) as? Bool == false)
            #expect(UserDefaults.standard.object(forKey: existingStyleKeys[1]) as? Bool == true)
            #expect(UserDefaults.standard.object(forKey: existingStyleKeys[2]) as? Bool == true)

            store.showCompactBudgetOverview = true
            store.showCompactSpentColumn = false
            store.showBudgetProgressBars = true

            #expect(UserDefaults.standard.object(forKey: compactOptionKeys[0]) as? Bool == true)
            #expect(UserDefaults.standard.object(forKey: compactOptionKeys[1]) as? Bool == false)
            #expect(UserDefaults.standard.object(forKey: existingStyleKeys[0]) as? Bool == true)
        }
    }

    /// Per-category progress-bar overrides are device-local and independent,
    /// so hiding one category never changes another.
    @Test func categoryProgressBarVisibilityPersistsPerCategory() {
        let key = "hiddenBudgetProgressCategoryIDs"
        withSavedDefaults(for: [key]) {
            let store = BudgetStore.previewInstance()
            #expect(!store.hiddenBudgetProgressCategoryIDs.contains("food"))
            #expect(!store.hiddenBudgetProgressCategoryIDs.contains("rent"))

            store.setBudgetProgressBarHidden(true, for: "food")
            #expect(store.hiddenBudgetProgressCategoryIDs.contains("food"))
            #expect(!store.hiddenBudgetProgressCategoryIDs.contains("rent"))
            #expect(UserDefaults.standard.stringArray(forKey: key) == ["food"])

            store.setBudgetProgressBarHidden(true, for: "rent")
            #expect(Set(UserDefaults.standard.stringArray(forKey: key) ?? []) == ["food", "rent"])

            store.setBudgetProgressBarHidden(false, for: "food")
            #expect(!store.hiddenBudgetProgressCategoryIDs.contains("food"))
            #expect(store.hiddenBudgetProgressCategoryIDs.contains("rent"))
            #expect(UserDefaults.standard.stringArray(forKey: key) == ["rent"])

            let reloaded = BudgetStore.previewInstanceLoadingPersistedPreferencesForTesting()
            #expect(reloaded.hiddenBudgetProgressCategoryIDs == ["rent"])
        }
    }

    /// GH #562: hiding budgeted amounts is a per-device display preference
    /// that defaults on so existing users see no change.
    @Test func budgetedAmountsPreferenceDefaultsOnAndPersists() {
        let key = "showBudgetedAmounts"
        withSavedDefaults(for: [key]) {
            let store = BudgetStore.previewInstance()
            #expect(store.showBudgetedAmounts)

            store.showBudgetedAmounts = false
            #expect(UserDefaults.standard.object(forKey: key) as? Bool == false)

            store.showBudgetedAmounts = true
            #expect(UserDefaults.standard.object(forKey: key) as? Bool == true)
        }
    }

    @Test func cleanOverviewDefaultsOnAndPersistsIndependently() {
        let cleanKey = "showCleanBudgetOverview"
        let compactKey = "showCompactBudgetOverview"
        withSavedDefaults(for: [cleanKey, compactKey]) {
            let store = BudgetStore.previewInstance()
            #expect(store.showCleanBudgetOverview)
            #expect(store.showCompactBudgetOverview)

            store.showCleanBudgetOverview = false
            #expect(UserDefaults.standard.object(forKey: cleanKey) as? Bool == false)
            #expect(store.showCompactBudgetOverview)
            #expect(UserDefaults.standard.object(forKey: compactKey) == nil)

            store.showCleanBudgetOverview = true
            store.showCompactBudgetOverview = false
            #expect(UserDefaults.standard.object(forKey: cleanKey) as? Bool == true)
            #expect(store.showCleanBudgetOverview)
            #expect(UserDefaults.standard.object(forKey: compactKey) as? Bool == false)
        }
    }

    @Test func inverseBudgetProgressPreferenceDefaultsOffAndPersists() {
        let key = "showInverseBudgetProgressBars"

        withSavedDefaults(for: [key]) {
            let store = BudgetStore.previewInstance()
            #expect(!store.showInverseBudgetProgressBars)

            store.showInverseBudgetProgressBars = true
            #expect(UserDefaults.standard.object(forKey: key) as? Bool == true)

            store.showInverseBudgetProgressBars = false
            #expect(UserDefaults.standard.object(forKey: key) as? Bool == false)
        }
    }

    /// The widgets show the same amount color and bars as the Budget tab, so
    /// changing any of these settings republishes their snapshot.
    @Test func widgetSnapshotFollowsStyleAndProgressBarSettings() {
        withSavedDefaults(for: [
            styleKey, "showBudgetProgressBars", "showInverseBudgetProgressBars", "hiddenBudgetProgressCategoryIDs",
        ]) {
            let dir = FileManager.default.temporaryDirectory
                .appendingPathComponent("BudgetStoreDisplayStyleTests-\(UUID().uuidString)", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let snapshots = WidgetSnapshotStore(containerURL: dir)
            let store = BudgetStore.previewInstance()
            store.widgetSnapshotStore = snapshots
            let fullySpent = CategoryBudget(
                month: "2026-08", categoryId: "fun", categoryName: "Fun Money",
                groupId: "g1", groupName: "Everyday", groupSortOrder: 0, categorySortOrder: 0,
                budgeted: 5000, spent: -5000, available: 0, carryover: 0
            )
            store.widgetBudgetMonth = BudgetMonth(month: "2026-08", categoryBudgets: [fullySpent])

            // Compact mutes a zero balance where Clean keeps it green.
            store.budgetDisplayStyle = .compact
            #expect(store.categoryBalanceColor(fullySpent) == .secondary)
            #expect(snapshots.read()?.categories.first?.amountColor == .secondary)

            store.budgetDisplayStyle = .clean
            #expect(store.categoryBalanceColor(fullySpent) == .green)
            #expect(snapshots.read()?.categories.first?.amountColor == .green)
            #expect(snapshots.read()?.categories.first?.progress == 1)

            store.showInverseBudgetProgressBars = true
            #expect(snapshots.read()?.progressBarsInverted == true)
            #expect(snapshots.read()?.categories.first?.progress == 0)

            // A bar the user hid in the Budget tab is gone from the widget too.
            store.setBudgetProgressBarHidden(true, for: "fun")
            #expect(snapshots.read()?.categories.first?.progress == nil)

            store.setBudgetProgressBarHidden(false, for: "fun")
            #expect(snapshots.read()?.categories.first?.progress == 0)

            // The widget has its own switch for showing bars, so the Budget
            // tab's doesn't take them away. It only switches off the tab's
            // direction and hidden bars, which apply while its bars show.
            store.setBudgetProgressBarHidden(true, for: "fun")
            store.showBudgetProgressBars = false
            #expect(snapshots.read()?.progressBarsInverted == false)
            #expect(snapshots.read()?.categories.first?.progress == 1)
        }
    }

    /// Raw values round-trip, and unknown raw values (from a future build)
    /// decode to nil so init falls back to the default rather than crashing.
    @Test func rawValueRoundTrip() {
        #expect(BudgetDisplayStyle.compact.rawValue == "compact")
        for style in BudgetDisplayStyle.allCases {
            #expect(BudgetDisplayStyle(rawValue: style.rawValue) == style)
        }
        #expect(BudgetDisplayStyle(rawValue: "table-3000") == nil)
    }
}
