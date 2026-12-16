import Foundation
import Testing
@testable import Actuali

@MainActor
struct SyncedIconStoreTests {
    private func makeStore() -> (AccountIconCustomizationStore, String) {
        let suite = "SyncedIconStoreTests-\(UUID().uuidString)"
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        return (AccountIconCustomizationStore(defaults: UserDefaults(suiteName: suite)!, applicationSupportDirectory: root), suite)
    }

    @Test func syncedIconsReplaceLocalOnesWithoutReportingAChange() {
        let (store, suite) = makeStore()
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        var changes = 0
        store.onChange = { _ in changes += 1 }
        store.setCategoryIcon("🎁", budgetID: "a", categoryID: "cat")
        #expect(changes == 1)
        store.applySynced(
            categories: ["cat": .init(icon: "lucide:gift", color: nil), "other": .init(icon: "emoji:🏠", color: nil)],
            accounts: ["acct": .init(icon: "symbol:house.fill", color: "E34D59")],
            budgetID: "a"
        )
        #expect(store.categoryIcons(for: "a") == ["cat": "lucide:gift", "other": "🏠"])
        #expect(store.customization(for: "a", accountID: "acct")?.symbolName == "house.fill")
        #expect(store.customization(for: "a", accountID: "acct")?.tintHex == "E34D59")
        #expect(changes == 1)
    }

    @Test func aClearedRowRemovesTheLocalIcon() {
        let (store, suite) = makeStore()
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        store.setCategoryIcon("🎁", budgetID: "a", categoryID: "cat")
        store.setSymbol("gift.fill", tintHex: "E34D59", budgetID: "a", accountID: "acct")
        store.applySynced(categories: ["cat": .init()], accounts: ["acct": .init()], budgetID: "a")
        #expect(store.categoryIcons(for: "a").isEmpty)
        #expect(store.customization(for: "a", accountID: "acct") == nil)
    }
}
