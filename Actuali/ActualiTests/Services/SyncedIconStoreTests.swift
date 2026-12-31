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
        store.setChangeHandler(for: "a") { _ in changes += 1 }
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
        store.setChangeHandler(for: "a") { change in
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
        store.setChangeHandler(for: "a") { changes.append($0) }
        let revision = store.revision
        store.setScheduleTile(icon: "🏠", tint: nil, budgetID: "a", scheduleID: "rent")
        #expect(store.scheduleIcons(for: "a") == ["rent": "🏠"])
        #expect(store.scheduleIcons(for: "b").isEmpty)
        #expect(store.revision != revision)
        store.setScheduleTile(icon: nil, tint: nil, budgetID: "a", scheduleID: "rent")
        #expect(store.scheduleIcons(for: "a").isEmpty)
        #expect(changes == [.schedule(budgetID: "a", id: "rent", icon: "🏠"), .schedule(budgetID: "a", id: "rent", icon: nil)])
    }

    @Test func settingOrClearingTheSameScheduleEmojiAgainReportsNothing() {
        let (store, suite) = makeStore()
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        var changes = 0
        store.setChangeHandler(for: "a") { _ in changes += 1 }
        store.setScheduleTile(icon: nil, tint: nil, budgetID: "a", scheduleID: "rent")
        store.setScheduleTile(icon: "🏠", tint: nil, budgetID: "a", scheduleID: "rent")
        store.setScheduleTile(icon: "🏠", tint: nil, budgetID: "a", scheduleID: "rent")
        #expect(changes == 1)
    }

    @Test(arguments: ["ab", "7", "🏠🏠", "lucide:not-a-real-icon", "not.a.real.symbol", ""])
    func aScheduleTileOnlyTakesAnIconThisDeviceCanDraw(invalid: String) {
        let (store, suite) = makeStore()
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        store.setScheduleTile(icon: invalid, tint: nil, budgetID: "a", scheduleID: "rent")
        #expect(store.scheduleIcons(for: "a").isEmpty)
        UserDefaults(suiteName: suite)!.set(["rent": invalid, "gym": "💪"], forKey: "scheduleEmojis.a")
        #expect(store.scheduleIcons(for: "a") == ["gym": "💪"])
    }

    @Test func syncedScheduleRowsSetAndClearIconsAndIgnoreAnythingElse() {
        let (store, suite) = makeStore()
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        var changes = 0
        store.setChangeHandler(for: "a") { _ in changes += 1 }
        store.setScheduleTile(icon: "🏠", tint: nil, budgetID: "a", scheduleID: "kept")
        store.setScheduleTile(icon: "💪", tint: nil, budgetID: "a", scheduleID: "cleared")
        store.setScheduleTile(icon: "💰", tint: nil, budgetID: "a", scheduleID: "replaced")
        changes = 0
        store.applySynced(
            categories: [:], accounts: [:],
            schedules: [
                "cleared": .init(icon: nil, color: nil),
                "replaced": .init(icon: "emoji:🎧", color: nil),
                "added": .init(icon: "emoji:📺", color: nil),
                "symbol": .init(icon: "symbol:house.fill", color: nil),
                "lucide": .init(icon: "lucide:house", color: nil),
                "unknown": .init(icon: "lucide:not-a-real-icon", color: nil),
                "word": .init(icon: "emoji:house", color: nil),
            ],
            budgetID: "a"
        )
        #expect(store.scheduleIcons(for: "a") == [
            "kept": "🏠", "replaced": "🎧", "added": "📺", "symbol": "house.fill", "lucide": "lucide:house",
        ])
        #expect(changes == 0)
    }

    @Test func clearingABudgetDropsItsScheduleEmoji() {
        let (store, suite) = makeStore()
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        store.setScheduleTile(icon: "🏠", tint: nil, budgetID: "a", scheduleID: "rent")
        store.setScheduleTile(icon: "💪", tint: nil, budgetID: "b", scheduleID: "gym")
        store.clear(budgetID: "a")
        #expect(store.scheduleIcons(for: "a").isEmpty)
        #expect(store.scheduleIcons(for: "b") == ["gym": "💪"])
    }

    @Test func aScheduleTintIsSetReadAndClearedBackToAutomatic() {
        let (store, suite) = makeStore()
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        var changes: [AccountIconCustomizationStore.Change] = []
        store.setChangeHandler(for: "a") { changes.append($0) }
        #expect(store.scheduleTints(for: "a").isEmpty)
        store.setScheduleTile(icon: "🏠", tint: .blue, budgetID: "a", scheduleID: "rent")
        #expect(store.scheduleTints(for: "a") == ["rent": .blue])
        #expect(store.scheduleTints(for: "b").isEmpty)
        store.setScheduleTile(icon: "🏠", tint: nil, budgetID: "a", scheduleID: "rent")
        #expect(store.scheduleTints(for: "a").isEmpty)
        #expect(store.scheduleIcons(for: "a") == ["rent": "🏠"])
        #expect(changes == [
            .schedule(budgetID: "a", id: "rent", icon: "🏠", tint: .blue),
            .schedule(budgetID: "a", id: "rent", icon: "🏠", tint: nil),
        ])
    }

    @Test func changingOnlyTheEmojiKeepsTheTintAndReportsBoth() {
        let (store, suite) = makeStore()
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        store.setScheduleTile(icon: nil, tint: .red, budgetID: "a", scheduleID: "rent")
        var changes: [AccountIconCustomizationStore.Change] = []
        store.setChangeHandler(for: "a") { changes.append($0) }
        store.setScheduleTile(icon: "🏠", tint: .red, budgetID: "a", scheduleID: "rent")
        #expect(changes == [.schedule(budgetID: "a", id: "rent", icon: "🏠", tint: .red)])
    }

    @Test func aBudgetsChangeStillReachesItsHandlerAfterAnotherBudgetRegisters() {
        let (store, suite) = makeStore()
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        var first: [AccountIconCustomizationStore.Change] = []
        var second: [AccountIconCustomizationStore.Change] = []
        store.setChangeHandler(for: "a") { first.append($0) }
        store.setChangeHandler(for: "b") { second.append($0) }
        store.setCategoryIcon("🎁", budgetID: "a", categoryID: "cat")
        #expect(first == [.category(budgetID: "a", id: "cat", icon: "🎁")])
        #expect(second.isEmpty)

        // Registering again replaces that budget's handler only.
        var replaced: [AccountIconCustomizationStore.Change] = []
        store.setChangeHandler(for: "b") { replaced.append($0) }
        store.setCategoryIcon("🏦", budgetID: "b", categoryID: "cat")
        store.setCategoryIcon("🎧", budgetID: "a", categoryID: "cat")
        #expect(replaced == [.category(budgetID: "b", id: "cat", icon: "🏦")])
        #expect(second.isEmpty)
        #expect(first.count == 2)
    }

    @Test func anUnknownStoredTintNameReadsAsAutomatic() {
        let (store, suite) = makeStore()
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        UserDefaults(suiteName: suite)!.set(["rent": "chartreuse", "gym": "teal"], forKey: "scheduleTints.a")
        #expect(store.scheduleTints(for: "a") == ["gym": .teal])
    }

    @Test func syncedScheduleRowsSetAndClearTheTint() {
        let (store, suite) = makeStore()
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        store.setScheduleTile(icon: nil, tint: .blue, budgetID: "a", scheduleID: "cleared")
        store.setScheduleTile(icon: nil, tint: .teal, budgetID: "a", scheduleID: "replaced")
        store.setScheduleTile(icon: nil, tint: .pink, budgetID: "a", scheduleID: "unknown")
        var changes = 0
        store.setChangeHandler(for: "a") { _ in changes += 1 }
        store.applySynced(
            categories: [:], accounts: [:],
            schedules: [
                "cleared": .init(icon: "emoji:🏠", color: nil, tint: nil),
                "replaced": .init(icon: nil, color: nil, tint: "mauve"),
                "unknown": .init(icon: nil, color: nil, tint: "chartreuse"),
                "added": .init(icon: "emoji:📺", color: nil, tint: "red"),
            ],
            budgetID: "a"
        )
        #expect(store.scheduleTints(for: "a") == ["replaced": .mauve, "added": .red])
        #expect(store.scheduleIcons(for: "a") == ["cleared": "🏠", "added": "📺"])
        #expect(changes == 0)
    }

    @Test func clearingABudgetDropsItsScheduleTints() {
        let (store, suite) = makeStore()
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        store.setScheduleTile(icon: nil, tint: .blue, budgetID: "a", scheduleID: "rent")
        store.setScheduleTile(icon: nil, tint: .teal, budgetID: "b", scheduleID: "gym")
        store.clear(budgetID: "a")
        #expect(store.scheduleTints(for: "a").isEmpty)
        #expect(store.scheduleTints(for: "b") == ["gym": .teal])
    }

    @Test func aRowValueCarriesTheTintAndEntriesWithoutOneReadAsBefore() {
        let value = SyncedIcon.encode(existing: nil, icon: "emoji:🏠", color: nil, tint: "blue")
        #expect(value == #"{"icon":"emoji:🏠","tint":"blue"}"#)
        #expect(SyncedIcon.decode(value) == .init(icon: "emoji:🏠", color: nil, tint: "blue"))
        #expect(SyncedIcon.decode(#"{"icon":"emoji:🏠"}"#) == .init(icon: "emoji:🏠", color: nil, tint: nil))
        #expect(SyncedIcon.encode(existing: nil, icon: "emoji:🏠", color: nil) == #"{"icon":"emoji:🏠"}"#)
        #expect(SyncedIcon.encode(existing: value, icon: "emoji:🏠", color: nil) == #"{"icon":"emoji:🏠"}"#)
        #expect(SyncedIcon.encode(existing: value, icon: nil, color: nil) == nil)
        #expect(SyncedIcon.decode(#"{"tint":"teal"}"#) == .init(icon: nil, color: nil, tint: "teal"))
    }

    @Test func reEncodingAnEntryWithKeepingTintLeavesAForeignTintAlone() {
        let existing = #"{"color":"3478F6","icon":"emoji:🏠","tint":"chartreuse"}"#
        #expect(
            SyncedIcon.encode(existing: existing, icon: "emoji:🎁", color: "E34D59", keepingTint: true)
                == #"{"color":"E34D59","icon":"emoji:🎁","tint":"chartreuse"}"#
        )
        #expect(SyncedIcon.encode(existing: existing, icon: nil, color: nil, keepingTint: true) == #"{"tint":"chartreuse"}"#)
    }
}
