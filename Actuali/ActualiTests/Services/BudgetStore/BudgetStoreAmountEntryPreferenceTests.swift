import Foundation
import Testing
@testable import Actuali

/// The "Conventional Amount Entry" setting must survive app launches, so the
/// setter has to reach UserDefaults under the key `init()` reads back.
///
/// Only the write half is covered. `previewInstance()` goes through
/// `init(forPreview:)`, which reads no UserDefaults at all, so a "defaults to
/// off" assertion against it passes whatever the real `init()` does — the
/// read stays uncovered rather than faked.
///
/// The calculator-keypad preference below covers both writes and the exact
/// UserDefaults read helper used by the production initializer.
@MainActor
struct BudgetStoreAmountEntryPreferenceTests {
    private let key = "conventionalAmountEntry"
    private let calculatorKey = "useCalculatorKeypad"

    /// Restores whatever the test host had, so the suite leaves no residue.
    private func withCleanDefaults(for key: String, _ body: () -> Void) {
        let original = UserDefaults.standard.object(forKey: key)
        UserDefaults.standard.removeObject(forKey: key)
        body()
        if let original {
            UserDefaults.standard.set(original, forKey: key)
        } else {
            UserDefaults.standard.removeObject(forKey: key)
        }
    }

    @Test func conventionalAmountEntryPersistsBothStates() {
        withCleanDefaults(for: key) {
            let store = BudgetStore.previewInstance()
            store.conventionalAmountEntry = true
            #expect(UserDefaults.standard.object(forKey: key) as? Bool == true)
            store.conventionalAmountEntry = false
            #expect(UserDefaults.standard.object(forKey: key) as? Bool == false)
        }
    }

    @Test func calculatorKeypadPreferencePersistsBothStates() {
        withCleanDefaults(for: calculatorKey) {
            let store = BudgetStore.previewInstance()
            store.useCalculatorKeypad = true
            #expect(UserDefaults.standard.object(forKey: calculatorKey) as? Bool == true)
            store.useCalculatorKeypad = false
            #expect(UserDefaults.standard.object(forKey: calculatorKey) as? Bool == false)
        }
    }

    @Test func calculatorKeypadPreferenceReadsDefaultAndStoredValues() {
        let suiteName = "BudgetStoreAmountEntryPreferenceTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        #expect(BudgetStore.loadPersistedBool(
            calculatorKey, default: false, from: defaults
        ) == false)

        defaults.set(true, forKey: calculatorKey)
        #expect(BudgetStore.loadPersistedBool(
            calculatorKey, default: false, from: defaults
        ) == true)

        defaults.set(false, forKey: calculatorKey)
        #expect(BudgetStore.loadPersistedBool(
            calculatorKey, default: true, from: defaults
        ) == false)
    }
}
