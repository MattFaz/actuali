import Foundation
import GRDB
import Testing
@testable import Actuali

/// The pass that brings a budget's synced icon and setting rows in step with the device.
@Suite(.serialized) @MainActor
struct BudgetStoreSyncedAppearanceTests {
    private let icons = AccountIconCustomizationStore.shared

    private func withStore(
        rows: [String: String] = [:], localCategoryIcons: [String: String] = [:],
        localScheduleTiles: [String: (icon: String, tint: CatppuccinAccent)] = [:], deletedScheduleIDs: Set<String> = [],
        localTint: String? = nil,
        _ body: (BudgetStore, String, DatabaseQueue) async throws -> Void
    ) async throws {
        let (store, manager, root) = makeFileBackedStore()
        let budgetId = "budget-\(UUID().uuidString)"
        let previousBudgetId = UserDefaults.standard.object(forKey: "currentBudgetId")
        defer {
            try? FileManager.default.removeItem(at: root)
            icons.clear(budgetID: budgetId)
            UserDefaults.standard.set(previousBudgetId, forKey: "currentBudgetId")
            UserDefaults.standard.removeObject(forKey: "syncedSettingsBase.\(budgetId)")
            UserDefaults.standard.removeObject(forKey: "reportMonthStartRule.\(budgetId)")
            for setting in BudgetStore.syncedSettings {
                UserDefaults.standard.removeObject(forKey: "\(setting.key).\(budgetId)")
            }
        }
        // fetchSchedules reads sort_order and custom_upcoming_length, which the shared schema omits.
        let scheduleTables = """
        \(TestSchema.rules);
        \(TestSchema.schedulesNextDate);
        CREATE TABLE schedules (
            id TEXT PRIMARY KEY, name TEXT, rule TEXT, active INTEGER DEFAULT 0,
            completed INTEGER DEFAULT 0, posts_transaction INTEGER DEFAULT 0,
            tombstone INTEGER DEFAULT 0, sort_order REAL, custom_upcoming_length TEXT
        );
        """
        try seedBudget(
            id: budgetId, in: manager,
            sql: localScheduleTiles.isEmpty ? TestSchema.upstream : TestSchema.upstream + scheduleTables
        )
        // The store holds its own connection to this file; wait out its writes instead of failing with SQLITE_BUSY.
        var configuration = Configuration()
        configuration.busyMode = .timeout(10)
        let queue = try DatabaseQueue(path: manager.databasePath(for: budgetId).path, configuration: configuration)
        try await queue.write { db in
            try db.execute(sql: "INSERT INTO accounts (id, name) VALUES ('acct', 'Checking')")
            try db.execute(sql: "INSERT INTO category_groups (id, name) VALUES ('group', 'Group')")
            try db.execute(sql: "INSERT INTO categories (id, name, cat_group) VALUES ('cat', 'Gifts', 'group')")
            for id in localScheduleTiles.keys {
                try db.execute(
                    sql: "INSERT INTO schedules (id, name, tombstone) VALUES (?, ?, ?)",
                    arguments: [id, id, deletedScheduleIDs.contains(id) ? 1 : 0]
                )
            }
            for (id, value) in rows {
                try db.execute(sql: "INSERT INTO preferences (id, value) VALUES (?, ?)", arguments: [id, value])
            }
        }
        for (id, icon) in localCategoryIcons {
            icons.setCategoryIcon(icon, budgetID: budgetId, categoryID: id)
        }
        for (id, tile) in localScheduleTiles {
            icons.setScheduleTile(icon: tile.icon, tint: tile.tint, budgetID: budgetId, scheduleID: id)
        }
        if let localTint {
            icons.setTint(localTint, budgetID: budgetId, accountID: "acct")
        }
        store.currentBudgetId = budgetId
        await store.loadLocalBudget(budgetId)
        try await body(store, budgetId, queue)
    }

    /// The budget file's rows under `prefix`, keyed by the rest of the id.
    private func rows(_ queue: DatabaseQueue, _ prefix: String) async throws -> [String: String?] {
        try await queue.read { db in
            var result: [String: String?] = [:]
            for row in try Row.fetchAll(db, sql: "SELECT id, value FROM preferences WHERE id LIKE ?", arguments: ["\(prefix)%"]) {
                let id: String = row["id"]
                let value: String? = row["value"]
                result[String(id.dropFirst(prefix.count))] = .some(value)
            }
            return result
        }
    }

    @Test func openingABudgetWritesNoSettings() async throws {
        try await withStore { _, _, queue in
            let written = try await rows(queue, SyncedSettings.prefix)
            #expect(written.isEmpty)
        }
    }

    /// Start day tomorrow puts today in the month before, whatever the date.
    @Test func theBudgetFollowsTheMonthStartDayAndTheCurrentMonthStaysOnScreen() async throws {
        let today = DayDate.today()
        let tomorrow = today.adding(days: 1)
        // On a month's last day that is the 1st, which leaves calendar months.
        let day = tomorrow.day
        try await withStore { store, _, queue in
            store.monthStartRule.day = day
            store.monthStartRule.holidays = [today.utcDate]
            let calendarMonth = store.currentMonthString()
            #expect(store.currentBudgetMonth?.month == calendarMonth)

            await store.setBudgetFollowsMonthStart(true)
            let on = try await rows(queue, SyncedSettings.prefix)
            #expect(on["budgetFollowsMonthStart"] == "true")
            #expect(on["monthStart"] == store.monthStartRule.syncedValue)
            #expect(store.budgetMonths.followsMonthStart)
            #expect(store.currentMonthString() == (day == 1 ? calendarMonth : BudgetMonthMath.prevMonth(calendarMonth)))
            #expect(store.currentBudgetMonth?.month == store.currentMonthString())

            // A new start day moves the months without waiting for a sync.
            store.monthStartRule.day = 1
            await store.reconcileSyncedAppearance()
            #expect(store.budgetMonths.isCalendar && store.budgetMonths.followsMonthStart)
            #expect(store.currentBudgetMonth?.month == calendarMonth)

            await store.setBudgetFollowsMonthStart(false)
            let off = try await rows(queue, SyncedSettings.prefix)
            #expect(off["budgetFollowsMonthStart"] == "false")
            #expect(store.budgetMonths == .calendar)
        }
    }

    @Test func aChangedMonthStartMovesTheSpendingWidgets() async throws {
        try await withStore { store, _, _ in
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("widgets-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            let widgets = WidgetSnapshotStore(containerURL: folder)
            store.widgetSnapshotStore = widgets

            store.monthStartRule.day = 15
            await store.monthStartRuleChanged()
            let dates = try #require(widgets.read()?.spendingMonthDates)
            #expect(dates.first % 100 == 15)
            #expect(dates.last % 100 == 14)

            store.monthStartRule.day = 1
            await store.monthStartRuleChanged()
            #expect(widgets.read() != nil)
            #expect(widgets.read()?.spendingMonthDates == nil)
        }
    }

    @Test func aChangedSettingIsWrittenOnTheNextPass() async throws {
        try await withStore { store, _, queue in
            store.showBalancePills.toggle()
            await store.reconcileSyncedAppearance()
            let written = try await rows(queue, SyncedSettings.prefix)
            #expect(written == ["showBalancePills": String(store.showBalancePills)])
        }
    }

    @Test(arguments: [true, false])
    func aSyncedSettingIsAppliedAndRemembered(value: Bool) async throws {
        try await withStore(rows: ["actuali:setting:hideIncomeGroup": String(value)]) { store, budgetId, _ in
            #expect(store.hideIncomeGroup == value)
            let base = UserDefaults.standard.dictionary(forKey: "syncedSettingsBase.\(budgetId)") as? [String: String]
            #expect(base?["hideIncomeGroup"] == String(value))
        }
    }

    @Test func aChangedMonthStartIsWrittenWithoutItsHolidays() async throws {
        try await withStore { store, _, queue in
            store.monthStartRule.holidays = [Date(timeIntervalSince1970: 0)]
            await store.reconcileSyncedAppearance()
            let untouched = try await rows(queue, SyncedSettings.prefix)
            #expect(untouched.isEmpty)

            store.monthStartRule.day = 25
            await store.reconcileSyncedAppearance()
            let written = try await rows(queue, SyncedSettings.prefix)
            #expect(written == [
                "monthStart": #"{"day":25,"adjustment":"none","weekend":["sat","sun"]}"#,
            ])
        }
    }

    @Test func aSyncedMonthStartIsAppliedAndKeepsLocalHolidays() async throws {
        try await withStore { store, budgetId, queue in
            let holidays: Set<Date> = [Date(timeIntervalSince1970: 0)]
            store.monthStartRule.holidays = holidays
            try await queue.write { db in
                try db.execute(
                    sql: "INSERT INTO preferences (id, value) VALUES (?, ?)",
                    arguments: ["actuali:setting:monthStart", #"{"day":25,"adjustment":"nextWorkingDay","weekend":["fri","sat"]}"#]
                )
            }
            await store.reconcileSyncedAppearance()
            let expected = MonthStartRule(day: 25, adjustment: .nextWorkingDay, weekendDays: [6, 7], holidays: holidays)
            #expect(store.monthStartRule == expected)
            #expect(MonthStartRule.load(for: budgetId) == expected)
        }
    }

    @Test func onlyIconsOfLiveCategoriesWithoutARowAreCopiedIn() async throws {
        try await withStore(localCategoryIcons: ["cat": "🎁", "deleted": "🏠"]) { _, _, queue in
            let written = try await rows(queue, SyncedIcon.categoryPrefix)
            #expect(written == ["cat": #"{"icon":"emoji:🎁"}"#])
        }
    }

    @Test func onlyTilesOfLiveSchedulesWithoutARowAreCopiedIn() async throws {
        try await withStore(
            localScheduleTiles: ["rent": ("🏠", .blue), "gone": ("💪", .teal)], deletedScheduleIDs: ["gone"]
        ) { _, _, queue in
            let written = try await rows(queue, SyncedIcon.schedulePrefix)
            #expect(written == ["rent": #"{"icon":"emoji:🏠","tint":"blue"}"#])
        }
    }

    @Test func openingABudgetCopiesATintWithoutACustomSymbol() async throws {
        try await withStore(localTint: "E34D59") { _, _, queue in
            let written = try await rows(queue, SyncedIcon.accountPrefix)
            #expect(written == ["acct": #"{"color":"E34D59"}"#])
        }
    }

    @Test func anExistingRowWinsOverTheLocalIcon() async throws {
        let row = #"{"icon":"emoji:🏠"}"#
        try await withStore(
            rows: ["actuali:icon:category:cat": row], localCategoryIcons: ["cat": "🎁"]
        ) { _, budgetId, queue in
            #expect(icons.categoryIcons(for: budgetId) == ["cat": "🏠"])
            let written = try await rows(queue, SyncedIcon.categoryPrefix)
            #expect(written == ["cat": row])
        }
    }

    @Test func accountLogoRoundTripsThroughPreferences() async throws {
        try await withStore { store, budgetId, queue in
            let url = try #require(AccountIconPickerSheet.faviconURL(for: "bank.example")).absoluteString
            await store.pushIconChange(.account(budgetID: budgetId, id: "acct", icon: nil, color: "3478F6", logoURL: url))
            let written = try await rows(queue, SyncedIcon.accountPrefix)
            #expect(SyncedIcon.values(in: written)["acct"] == .init(icon: "logo:\(url)", color: "3478F6"))
            await store.reconcileSyncedAppearance()
            #expect(icons.customization(for: budgetId, accountID: "acct")?.logoURL == url)
        }
    }

    @Test func choosingAnIconKeepsFieldsAnotherAppStored() async throws {
        try await withStore(rows: ["actuali:icon:category:cat": #"{"icon":"emoji:🏠","other":"x"}"#]) { store, budgetId, queue in
            await store.pushIconChange(.category(budgetID: budgetId, id: "cat", icon: "🎁"))
            let written = try await rows(queue, SyncedIcon.categoryPrefix)
            #expect(written == ["cat": #"{"icon":"emoji:🎁","other":"x"}"#])

            await store.pushIconChange(.category(budgetID: "another", id: "cat", icon: "🏦"))
            let unchanged = try await rows(queue, SyncedIcon.categoryPrefix)
            #expect(unchanged == ["cat": #"{"icon":"emoji:🎁","other":"x"}"#])
        }
    }

    @Test func changingACategoryOrAccountIconKeepsAForeignTintByteForByte() async throws {
        try await withStore(rows: [
            "actuali:icon:category:cat": #"{"icon":"emoji:🏠","tint":"chartreuse"}"#,
            "actuali:icon:account:acct": #"{"color":"3478F6","icon":"symbol:house.fill","tint":"teal"}"#,
        ]) { store, budgetId, queue in
            await store.pushIconChange(.category(budgetID: budgetId, id: "cat", icon: "🎁"))
            await store.pushIconChange(.account(budgetID: budgetId, id: "acct", icon: "star.fill", color: "E34D59", logoURL: nil))
            let categories = try await rows(queue, SyncedIcon.categoryPrefix)
            let accounts = try await rows(queue, SyncedIcon.accountPrefix)
            #expect(categories == ["cat": #"{"icon":"emoji:🎁","tint":"chartreuse"}"#])
            #expect(accounts == ["acct": #"{"color":"E34D59","icon":"symbol:star.fill","tint":"teal"}"#])
        }
    }

    @Test func aScheduleIconIsWrittenToItsOwnRowAndKeepsOtherFields() async throws {
        try await withStore(rows: ["actuali:icon:schedule:rent": #"{"icon":"emoji:🏠","other":"x"}"#]) { store, budgetId, queue in
            await store.pushIconChange(.schedule(budgetID: budgetId, id: "rent", icon: "🎧"))
            await store.pushIconChange(.schedule(budgetID: budgetId, id: "gym", icon: "💪"))
            await store.pushIconChange(.schedule(budgetID: "another", id: "gym", icon: "🏦"))
            let written = try await rows(queue, SyncedIcon.schedulePrefix)
            #expect(written == ["rent": #"{"icon":"emoji:🎧","other":"x"}"#, "gym": #"{"icon":"emoji:💪"}"#])
            #expect(try await rows(queue, SyncedIcon.categoryPrefix).isEmpty)
        }
    }

    @Test func aSyncedScheduleIconIsAppliedWhenTheBudgetOpens() async throws {
        try await withStore(rows: [
            "actuali:icon:schedule:rent": #"{"icon":"emoji:🏠"}"#,
            "actuali:icon:schedule:gym": #"{"icon":"lucide:dumbbell"}"#,
            "actuali:icon:schedule:lamp": #"{"icon":"lucide:no-such-icon"}"#,
            "actuali:icon:schedule:odd": #"{"icon":"symbol:no.such.symbol"}"#,
        ]) { _, budgetId, _ in
            #expect(icons.scheduleIcons(for: budgetId) == ["rent": "🏠", "gym": "lucide:dumbbell"])
        }
    }

    @Test func symbolAndLucideTilesRoundTripWithTheirTint() async throws {
        try await withStore { store, budgetId, queue in
            await store.pushIconChange(.schedule(budgetID: budgetId, id: "rent", icon: "house.fill", tint: .teal))
            await store.pushIconChange(.schedule(budgetID: budgetId, id: "gym", icon: "lucide:dumbbell", tint: .peach))
            let written = try await rows(queue, SyncedIcon.schedulePrefix)
            #expect(written == [
                "rent": #"{"icon":"symbol:house.fill","tint":"teal"}"#,
                "gym": #"{"icon":"lucide:dumbbell","tint":"peach"}"#,
            ])
            // A device reading the rows back gets the same local names and tints.
            icons.applySynced(categories: [:], accounts: [:], schedules: SyncedIcon.values(in: written), budgetID: budgetId)
            #expect(icons.scheduleIcons(for: budgetId) == ["rent": "house.fill", "gym": "lucide:dumbbell"])
            #expect(icons.scheduleTints(for: budgetId) == ["rent": .teal, "gym": .peach])
        }
    }

    @Test func localSymbolAndLucideTilesAreCopiedIntoRowsWithTheirTint() async throws {
        try await withStore(localScheduleTiles: ["rent": ("house.fill", .teal), "gym": ("lucide:dumbbell", .peach)]) { _, _, queue in
            let written = try await rows(queue, SyncedIcon.schedulePrefix)
            #expect(written == [
                "rent": #"{"icon":"symbol:house.fill","tint":"teal"}"#,
                "gym": #"{"icon":"lucide:dumbbell","tint":"peach"}"#,
            ])
        }
    }

    @Test func deletingAScheduleRemovesItsIconAndClearsItsRow() async throws {
        try await withStore(rows: ["actuali:icon:schedule:rent": #"{"icon":"emoji:🏠"}"#]) { store, budgetId, queue in
            let schedule = ScheduleSummary(
                id: "rent", name: "Rent", ruleId: nil, nextDate: nil, nextDateRowId: nil, baseNextDateTs: nil,
                accountId: nil, payeeId: nil, amount: nil, amountOp: .isExactly, dateOp: nil,
                dateCondition: nil, postsTransaction: false, completed: false,
                customUpcomingLength: nil, sortOrder: nil, isCustom: false,
                conditionsJSON: nil, actionsJSON: nil
            )
            #expect(icons.scheduleIcons(for: budgetId) == ["rent": "🏠"])
            try await store.deleteSchedule(schedule)
            #expect(icons.scheduleIcons(for: budgetId).isEmpty)
            #expect(try await rows(queue, SyncedIcon.schedulePrefix)["rent"] == .some(nil))
        }
    }

    @Test func aScheduleTintIsWrittenWithTheIconAndClearedBackToAutomatic() async throws {
        try await withStore(rows: ["actuali:icon:schedule:rent": #"{"icon":"emoji:🏠","other":"x"}"#]) { store, budgetId, queue in
            await store.pushIconChange(.schedule(budgetID: budgetId, id: "rent", icon: "🏠", tint: .blue))
            await store.pushIconChange(.schedule(budgetID: budgetId, id: "gym", icon: nil, tint: .teal))
            var written = try await rows(queue, SyncedIcon.schedulePrefix)
            #expect(written == [
                "rent": #"{"icon":"emoji:🏠","other":"x","tint":"blue"}"#, "gym": #"{"tint":"teal"}"#,
            ])
            await store.pushIconChange(.schedule(budgetID: budgetId, id: "rent", icon: "🏠", tint: nil))
            await store.pushIconChange(.schedule(budgetID: budgetId, id: "gym", icon: nil, tint: nil))
            written = try await rows(queue, SyncedIcon.schedulePrefix)
            #expect(written["rent"] == #"{"icon":"emoji:🏠","other":"x"}"#)
            #expect(written["gym"] == .some(nil))
        }
    }

    @Test func syncedScheduleTintsAreAppliedAndOlderEntriesStillRead() async throws {
        try await withStore(rows: [
            "actuali:icon:schedule:rent": #"{"icon":"emoji:🏠","tint":"blue"}"#,
            "actuali:icon:schedule:gym": #"{"icon":"emoji:💪"}"#,
            "actuali:icon:schedule:odd": #"{"icon":"emoji:🎧","tint":"chartreuse"}"#,
        ]) { _, budgetId, _ in
            #expect(icons.scheduleTints(for: budgetId) == ["rent": .blue])
            #expect(icons.scheduleIcons(for: budgetId) == ["rent": "🏠", "gym": "💪", "odd": "🎧"])
        }
    }

    @Test func deletingAScheduleAlsoRemovesItsTintAndClearsItsRow() async throws {
        try await withStore(rows: ["actuali:icon:schedule:rent": #"{"tint":"blue"}"#]) { store, budgetId, queue in
            let schedule = ScheduleSummary(
                id: "rent", name: "Rent", ruleId: nil, nextDate: nil, nextDateRowId: nil, baseNextDateTs: nil,
                accountId: nil, payeeId: nil, amount: nil, amountOp: .isExactly, dateOp: nil,
                dateCondition: nil, postsTransaction: false, completed: false,
                customUpcomingLength: nil, sortOrder: nil, isCustom: false,
                conditionsJSON: nil, actionsJSON: nil
            )
            #expect(icons.scheduleTints(for: budgetId) == ["rent": .blue])
            try await store.deleteSchedule(schedule)
            #expect(icons.scheduleTints(for: budgetId).isEmpty)
            #expect(try await rows(queue, SyncedIcon.schedulePrefix)["rent"] == .some(nil))
        }
    }
}
