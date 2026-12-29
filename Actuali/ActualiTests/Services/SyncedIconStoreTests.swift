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

    @Test(arguments: ["not json", "[]", #"{"icon":"🏠"}"#, #"{"icon":1}"#, #"{"color":42}"#, #"{"color":"12345Z"}"#])
    func aMalformedRowKeepsTheLocalIconWhileANullOneClearsIt(malformed: String) {
        let (store, suite) = makeStore()
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        for id in ["bad", "cleared"] {
            store.setCategoryIcon("🎁", budgetID: "a", categoryID: id)
            store.setSymbol("gift.fill", tintHex: "E34D59", budgetID: "a", accountID: id)
        }
        let values = SyncedIcon.values(in: ["bad": malformed, "cleared": nil])
        store.applySynced(categories: values, accounts: values, budgetID: "a")
        #expect(store.categoryIcons(for: "a") == ["bad": "🎁"])
        #expect(store.customization(for: "a", accountID: "bad")?.symbolName == "gift.fill")
        #expect(store.customization(for: "a", accountID: "cleared") == nil)
    }

    @Test func changingTheDefaultIconsTintReportsTheNewColor() {
        let (store, suite) = makeStore()
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        var tint: String?
        store.onChange = { change in
            if case .account("a", "acct", nil, let color, nil) = change {
                tint = color
            }
        }
        store.setTint("E34D59", budgetID: "a", accountID: "acct")
        #expect(tint == "E34D59")
    }

    @Test func aRowWithOnlyAColorKeepsTheAccountTint() {
        let (store, suite) = makeStore()
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        store.setSymbol("gift.fill", tintHex: "3478F6", budgetID: "a", accountID: "acct")
        store.applySynced(categories: [:], accounts: ["acct": .init(icon: nil, color: "E34D59")], budgetID: "a")
        #expect(store.customization(for: "a", accountID: "acct")
            == AccountIconCustomization(symbolName: nil, tintHex: "E34D59", photoFilename: nil))
    }

    @Test(arguments: ["symbol:not.a.real.symbol", "lucide:not-a-real-icon", "emoji:house.fill", "symbol:🎁"])
    func anIconThisDeviceCannotDrawKeepsTheLocalOne(key: String) {
        let (store, suite) = makeStore()
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        store.setCategoryIcon("🎁", budgetID: "a", categoryID: "cat")
        store.setSymbol("gift.fill", tintHex: "E34D59", budgetID: "a", accountID: "acct")
        store.applySynced(
            categories: ["cat": .init(icon: key)], accounts: ["acct": .init(icon: key)], budgetID: "a"
        )
        #expect(store.categoryIcons(for: "a") == ["cat": "🎁"])
        #expect(store.customization(for: "a", accountID: "acct")?.symbolName == "gift.fill")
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

    @Test func aScheduleEmojiIsSetReadAndClearedBackToTheMonogram() {
        let (store, suite) = makeStore()
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        var changes: [AccountIconCustomizationStore.Change] = []
        store.onChange = { changes.append($0) }
        let revision = store.revision
        store.setScheduleEmoji("🏠", budgetID: "a", scheduleID: "rent")
        #expect(store.scheduleEmojis(for: "a") == ["rent": "🏠"])
        #expect(store.scheduleEmojis(for: "b").isEmpty)
        #expect(store.revision != revision)
        store.setScheduleEmoji(nil, budgetID: "a", scheduleID: "rent")
        #expect(store.scheduleEmojis(for: "a").isEmpty)
        #expect(changes == [.schedule(budgetID: "a", id: "rent", icon: "🏠"), .schedule(budgetID: "a", id: "rent", icon: nil)])
    }

    @Test func settingOrClearingTheSameScheduleEmojiAgainReportsNothing() {
        let (store, suite) = makeStore()
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        var changes = 0
        store.onChange = { _ in changes += 1 }
        store.setScheduleEmoji(nil, budgetID: "a", scheduleID: "rent")
        store.setScheduleEmoji("🏠", budgetID: "a", scheduleID: "rent")
        store.setScheduleEmoji("🏠", budgetID: "a", scheduleID: "rent")
        #expect(changes == 1)
    }

    @Test(arguments: ["house", "ab", "7", "🏠🏠", "lucide:house", ""])
    func aScheduleTileOnlyTakesAnEmoji(invalid: String) {
        let (store, suite) = makeStore()
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        store.setScheduleEmoji(invalid, budgetID: "a", scheduleID: "rent")
        #expect(store.scheduleEmojis(for: "a").isEmpty)
        UserDefaults(suiteName: suite)!.set(["rent": invalid, "gym": "💪"], forKey: "scheduleEmojis.a")
        #expect(store.scheduleEmojis(for: "a") == ["gym": "💪"])
    }

    @Test func syncedScheduleRowsSetAndClearEmojiAndIgnoreAnythingElse() {
        let (store, suite) = makeStore()
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        var changes = 0
        store.onChange = { _ in changes += 1 }
        store.setScheduleEmoji("🏠", budgetID: "a", scheduleID: "kept")
        store.setScheduleEmoji("💪", budgetID: "a", scheduleID: "cleared")
        store.setScheduleEmoji("💰", budgetID: "a", scheduleID: "replaced")
        changes = 0
        store.applySynced(
            categories: [:], accounts: [:],
            schedules: [
                "cleared": .init(icon: nil, color: nil),
                "replaced": .init(icon: "emoji:🎧", color: nil),
                "added": .init(icon: "emoji:📺", color: nil),
                "kept": .init(icon: "symbol:house.fill", color: nil),
                "lucide": .init(icon: "lucide:house", color: nil),
                "word": .init(icon: "emoji:house", color: nil),
            ],
            budgetID: "a"
        )
        #expect(store.scheduleEmojis(for: "a") == ["kept": "🏠", "replaced": "🎧", "added": "📺"])
        #expect(changes == 0)
    }

    @Test func clearingABudgetDropsItsScheduleEmoji() {
        let (store, suite) = makeStore()
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        store.setScheduleEmoji("🏠", budgetID: "a", scheduleID: "rent")
        store.setScheduleEmoji("💪", budgetID: "b", scheduleID: "gym")
        store.clear(budgetID: "a")
        #expect(store.scheduleEmojis(for: "a").isEmpty)
        #expect(store.scheduleEmojis(for: "b") == ["gym": "💪"])
    }
}
