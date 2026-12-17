import Foundation
import Testing
@testable import Actuali

@Suite(.serialized) @MainActor
struct BudgetStorePerBudgetSettingsTests {
    private func withBudgets(_ body: (BudgetStore, String, String) -> Void) {
        let defaults = UserDefaults.standard
        let (a, b) = ("settings-a-\(UUID().uuidString)", "settings-b-\(UUID().uuidString)")
        let previousBudgetId = defaults.object(forKey: "currentBudgetId")
        defer {
            defaults.set(previousBudgetId, forKey: "currentBudgetId")
            for key in BudgetStore.syncedSettings.map(\.key) {
                for id in [a, b] {
                    defaults.removeObject(forKey: "\(key).\(id)")
                }
            }
        }
        body(BudgetStore.previewInstance(), a, b)
    }

    /// The keys are the row ids Actua reads, so they can't change.
    @Test func theSyncedKeysMatchActua() {
        #expect(Set(BudgetStore.syncedSettings.map(\.key)) == [
            "showHiddenCategories", "showBudgetProgressBars", "showGroupTotals", "showBalancePills",
            "showGoalIcons", "hideIncomeGroup", "showAccountRunningBalance", "conventionalAmountEntry",
        ])
    }

    @Test func changingASettingLeavesOtherBudgetsAlone() {
        withBudgets { store, a, b in
            for (key, path, _) in BudgetStore.syncedSettings {
                store.currentBudgetId = b
                let original = store[keyPath: path]
                store.currentBudgetId = a
                store[keyPath: path] = !original
                store.currentBudgetId = b
                #expect(store[keyPath: path] == original, "\(key) leaked into another budget")
                store.currentBudgetId = a
                #expect(store[keyPath: path] == !original, "\(key) was not kept")
            }
        }
    }

    @Test func aBudgetStartsFromTheAppWideValueUntilItHasItsOwn() {
        let id = "settings-\(UUID().uuidString)"
        let key = "settingsTest-\(UUID().uuidString)"
        let defaults = UserDefaults.standard
        defer {
            defaults.removeObject(forKey: key)
            defaults.removeObject(forKey: "\(key).\(id)")
        }
        #expect(BudgetStore.loadBudgetSetting(key, default: true, for: id))
        defaults.set(false, forKey: key)
        #expect(!BudgetStore.loadBudgetSetting(key, default: true, for: id))
        defaults.set(true, forKey: "\(key).\(id)")
        #expect(BudgetStore.loadBudgetSetting(key, default: true, for: id))
        #expect(!BudgetStore.loadBudgetSetting(key, default: true, for: nil))
    }
}
