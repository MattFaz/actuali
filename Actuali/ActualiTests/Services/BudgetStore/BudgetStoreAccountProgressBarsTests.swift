import Foundation
import Testing
@testable import Actuali

/// Tests share `UserDefaults.standard` keys, so run one at a time.
@Suite(.serialized)
@MainActor
struct BudgetStoreAccountProgressBarsTests {
    private let key = "showAccountProgressBars"

    @Test func accountProgressBarsShowByDefault() {
        let saved = UserDefaults.standard.object(forKey: key)
        defer { restore(saved) }
        UserDefaults.standard.removeObject(forKey: key)

        #expect(BudgetStore.previewInstance().showAccountProgressBars)
    }

    @Test func hidingAccountProgressBarsPersists() {
        let saved = UserDefaults.standard.object(forKey: key)
        defer { restore(saved) }

        let store = BudgetStore.previewInstance()
        store.showAccountProgressBars = false
        #expect(UserDefaults.standard.object(forKey: key) as? Bool == false)

        store.showAccountProgressBars = true
        #expect(UserDefaults.standard.object(forKey: key) as? Bool == true)
    }

    private func restore(_ saved: Any?) {
        if let saved {
            UserDefaults.standard.set(saved, forKey: key)
        } else {
            UserDefaults.standard.removeObject(forKey: key)
        }
    }
}
