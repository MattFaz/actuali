import Foundation
import Testing
@testable import Actuali

@Suite(.serialized) @MainActor
struct BudgetStoreAccentTests {
    private func restoring(_ body: () -> Void) {
        let saved = UserDefaults.standard.object(forKey: CatppuccinAccent.defaultsKey)
        defer {
            if let saved {
                UserDefaults.standard.set(saved, forKey: CatppuccinAccent.defaultsKey)
            } else {
                UserDefaults.standard.removeObject(forKey: CatppuccinAccent.defaultsKey)
            }
        }
        body()
    }

    @Test func choosingAnAccentPersistsAndDefaultClearsIt() {
        restoring {
            let store = BudgetStore.previewInstance()
            store.accent = .teal
            #expect(CatppuccinAccent.persisted == .teal)
            store.accent = nil
            #expect(CatppuccinAccent.persisted == nil)
        }
    }

    @Test func anUnknownSavedAccentFallsBackToTheDefault() {
        restoring {
            UserDefaults.standard.set("not-a-color", forKey: CatppuccinAccent.defaultsKey)
            #expect(CatppuccinAccent.persisted == nil)
        }
    }
}
