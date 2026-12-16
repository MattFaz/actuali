import Foundation
import Testing
@testable import Actuali

@MainActor
struct BudgetStoreAccountProgressBarsTests {
    @Test func progressBarsDefaultToOnAndRestoreBothStates() {
        let key = "showAccountProgressBars"
        let defaults = UserDefaults.standard
        let saved = defaults.object(forKey: key)
        defer { defaults.set(saved, forKey: key) }
        defaults.removeObject(forKey: key)

        #expect(BudgetStore.loadAccountProgressBars())

        let store = BudgetStore.previewInstance()
        store.showAccountProgressBars = false
        #expect(!BudgetStore.loadAccountProgressBars())

        store.showAccountProgressBars = true
        #expect(defaults.object(forKey: key) as? Bool == true)
        #expect(BudgetStore.loadAccountProgressBars())
    }
}
