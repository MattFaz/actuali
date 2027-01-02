import Combine
import Foundation
import GRDB
import Testing
@testable import Actuali

/// `runGoalTemplates` scoped to one category (the Budget tab's per-category
/// "Apply Budget Template" action, GH #495) or to one group's categories (the
/// group header's long-press actions).
@MainActor
struct BudgetStoreGoalTemplateTests {
    /// Three categories in two groups with `#template` notes in their own budget file, opened
    /// the same way the loan-payment tests do.
    private func makeStore() async throws -> (BudgetStore, URL) {
        let (store, manager, root) = makeFileBackedStore()
        let budgetId = "budget-\(UUID().uuidString)"
        try seedBudget(id: budgetId, in: manager, sql: TestSchema.upstream + """

        INSERT INTO category_groups (id, name) VALUES ('grp_1', 'Bills'), ('grp_2', 'Fun');
        INSERT INTO categories (id, name, cat_group) VALUES
            ('cat_a', 'Rent', 'grp_1'),
            ('cat_b', 'Power', 'grp_1'),
            ('cat_c', 'Games', 'grp_2');
        INSERT INTO category_mapping (id, transferId) VALUES
            ('cat_a', 'cat_a'),
            ('cat_b', 'cat_b'),
            ('cat_c', 'cat_c');
        CREATE TABLE IF NOT EXISTS notes (id TEXT PRIMARY KEY, note TEXT);
        INSERT INTO notes (id, note) VALUES
            ('cat_a', '#template 10'),
            ('cat_b', '#template 20'),
            ('cat_c', '#template 30');
        """)
        await store.loadLocalBudget(budgetId)
        store.currentBudgetId = budgetId
        return (store, root)
    }

    @Test func goalProgressFollowsNotesAndTheFlagAcrossMonths() async throws {
        let (store, root) = try await makeStore()
        defer { try? FileManager.default.removeItem(at: root) }
        try await store.saveNote(id: "cat_a", note: "#goal 800")
        try await store.saveNote(id: "cat_b", note: "#template 300 by 2030-12")
        await store.fetchBudgetMonth("2026-07")
        let rent = try #require(store.currentBudgetMonth?.categoryBudgets.first { $0.categoryId == "cat_a" })
        #expect(!store.categoryForProgress(rent).showsProgressBar)
        await store.setGoalTemplatesEnabled(true)
        #expect(store.categoryForProgress(rent).goalTarget == GoalProgressTarget(mode: .balance, balanceGoal: 80000, firstKind: .goal))
        await store.fetchBudgetMonth("2026-08")
        let power = try #require(store.currentBudgetMonth?.categoryBudgets.first { $0.categoryId == "cat_b" })
        #expect(store.categoryForProgress(power).goalTarget == GoalProgressTarget(mode: .monthlyRequest, balanceGoal: 30000, firstKind: .by))
        try await store.saveNote(id: "cat_a", note: "Rent")
        #expect(!store.categoryForProgress(rent).usesGoalProgress)
        await store.setGoalTemplatesEnabled(false)
        #expect(!store.categoryForProgress(power).usesGoalProgress)
    }

    @Test func scheduleProgressUsesLoadedSchedulesAndRefreshesAfterAnEdit() async throws {
        let (store, root) = try await makeStore()
        defer { try? FileManager.default.removeItem(at: root) }
        store.schedules = [ScheduleSummary(
            id: "s", name: " Rent ", amount: .fixed(-12500), amountOp: .isExactly,
            postsTransaction: true, completed: false, isCustom: false
        )]
        await store.setGoalTemplatesEnabled(true)
        try await store.saveNote(id: "cat_a", note: "#template schedule Rent")
        let rent = try #require(store.currentBudgetMonth?.categoryBudgets.first { $0.categoryId == "cat_a" })
        #expect(store.categoryForProgress(rent).goalTarget?.balanceGoal == 12500)
        var template = try GoalTemplateParser.parse("#template schedule Renamed")
        template.scheduleId = "s"
        try await store.saveAutomations(categoryId: "cat_a", templates: [template], cleanup: [], cleanupGroups: [])
        #expect(store.categoryForProgress(rent).goalTarget?.balanceGoal == 12500)
    }

    private func symbol(_ store: BudgetStore) -> String? {
        guard let rent = store.currentBudgetMonth?.categoryBudgets.first(where: { $0.categoryId == "cat_a" }) else { return nil }
        return store.categoryForProgress(rent).goalTarget?.firstKind.map(BudgetStore.targetSymbol)
    }

    @Test func firstTemplateDeterminesSymbolAcrossMonths() async throws {
        let (store, root) = try await makeStore()
        defer { try? FileManager.default.removeItem(at: root) }
        await store.setGoalTemplatesEnabled(true)
        try await store.saveNote(id: "cat_a", note: "#template 10\n#template 50 by 2030-12")
        await store.fetchBudgetMonth("2026-08")
        #expect(symbol(store) == "repeat")
    }

    @Test func removingTemplateNoteInvalidatesIconsAndIgnoresStoredCopy() async throws {
        let (store, root) = try await makeStore()
        await store.setGoalTemplatesEnabled(true)
        defer { try? FileManager.default.removeItem(at: root) }

        #expect(await store.runGoalTemplates(month: "2026-09", action: .apply, categoryId: "cat_a") == .applied(1))
        #expect(symbol(store) == "repeat")
        let version = store.dataVersion
        try await store.saveNote(id: "cat_a", note: "Rent")
        #expect(store.dataVersion > version)
        #expect(symbol(store) == nil)
    }

    @Test func changingAutomationSourceRefreshesIconsOffline() async throws {
        let (store, root) = try await makeStore()
        await store.setGoalTemplatesEnabled(true)
        defer { try? FileManager.default.removeItem(at: root) }

        let version = store.dataVersion
        let target = try GoalTemplateParser.parse("#template schedule Rent")
        try await store.saveAutomations(categoryId: "cat_a", templates: [target], cleanup: [], cleanupGroups: [])
        #expect(store.dataVersion > version)
        #expect(symbol(store) == "calendar")

        let savedVersion = store.dataVersion
        try await store.unmigrateAutomations(categoryId: "cat_a", note: "#template 10")
        #expect(store.dataVersion > savedVersion)
        #expect(symbol(store) == "repeat")
    }

    @Test func singleCategoryApplyChangesOnlyThatCategory() async throws {
        let (store, root) = try await makeStore()
        defer { try? FileManager.default.removeItem(at: root) }

        #expect(await store.runGoalTemplates(
            month: "2026-09", action: .apply, categoryId: "cat_a"
        ) == .applied(1))

        // `#template 10` budgets $10.00; the sibling stays at zero — the run
        // must not leak past the category it was scoped to.
        let month = try #require(store.currentBudgetMonth)
        let budgeted = Dictionary(
            uniqueKeysWithValues: month.allCategoryBudgets.map { ($0.categoryId, $0.budgeted) }
        )
        #expect(budgeted["cat_a"] == 1000)
        #expect(budgeted["cat_b"] == 0)
    }

    @Test func groupApplyChangesOnlyThatGroupsCategories() async throws {
        let (store, root) = try await makeStore()
        defer { try? FileManager.default.removeItem(at: root) }

        #expect(await store.runGoalTemplates(
            month: "2026-09", action: .apply, categoryIds: ["cat_a", "cat_b"]
        ) == .applied(2))

        // Both of the group's categories are budgeted; the category in the
        // other group stays at zero.
        let month = try #require(store.currentBudgetMonth)
        let budgeted = Dictionary(
            uniqueKeysWithValues: month.allCategoryBudgets.map { ($0.categoryId, $0.budgeted) }
        )
        #expect(budgeted["cat_a"] == 1000)
        #expect(budgeted["cat_b"] == 2000)
        #expect(budgeted["cat_c"] == 0)
    }

    /// Month-end cleanup reads its roles from notes: it creates the pool they
    /// name, stores the roles, and moves the source's leftover to the sink.
    @Test func cleanupMovesALeftoverThroughAPoolNamedInNotes() async throws {
        let (store, manager, root) = makeFileBackedStore()
        defer { try? FileManager.default.removeItem(at: root) }
        let budgetId = "budget-\(UUID().uuidString)"
        try seedBudget(id: budgetId, in: manager, sql: TestSchema.upstream + """

        INSERT INTO category_groups (id, name) VALUES ('grp_1', 'Bills');
        INSERT INTO categories (id, name, cat_group) VALUES
            ('cat_a', 'Rent', 'grp_1'), ('cat_b', 'Savings', 'grp_1'), ('cat_c', 'Power', 'grp_1');
        INSERT INTO category_mapping (id, transferId) VALUES
            ('cat_a', 'cat_a'), ('cat_b', 'cat_b'), ('cat_c', 'cat_c');
        INSERT INTO zero_budgets (id, month, category, amount) VALUES
            ('202609-cat_a', 202609, 'cat_a', 5000),
            ('202609-cat_b', 202609, 'cat_b', 1000),
            ('202609-cat_c', 202609, 'cat_c', 700);
        CREATE TABLE IF NOT EXISTS notes (id TEXT PRIMARY KEY, note TEXT);
        INSERT INTO notes (id, note) VALUES
            ('cat_a', '#cleanup Spare source'), ('cat_b', '#cleanup Spare sink');
        """)
        await store.loadLocalBudget(budgetId)
        store.currentBudgetId = budgetId

        guard case .completed = await store.runCleanup(month: "2026-09") else {
            Issue.record("cleanup failed")
            return
        }

        let month = try #require(store.currentBudgetMonth)
        let budgeted = Dictionary(
            uniqueKeysWithValues: month.allCategoryBudgets.map { ($0.categoryId, $0.budgeted) }
        )
        #expect(budgeted == ["cat_a": 0, "cat_b": 6000, "cat_c": 700])

        let database = try DatabaseQueue(path: manager.databasePath(for: budgetId).path)
        let pools = try await database.read { try String.fetchAll($0, sql: "SELECT id FROM cleanup_groups WHERE tombstone = 0 AND name = 'Spare'") }
        let pool = try #require(pools.first)
        #expect(pools.count == 1)
        let roles = try await database.read {
            try String.fetchOne($0, sql: "SELECT cleanup_def FROM categories WHERE id = 'cat_a'")
        }
        #expect(roles.flatMap(CleanupTemplate.decodeArray(fromJSON:)) == [.source(groupId: pool)])
        // Without messages the other devices would never see any of it.
        let synced = try await database.read {
            try Set(String.fetchAll($0, sql: "SELECT DISTINCT dataset FROM messages_crdt"))
        }
        #expect(synced.isSuperset(of: ["cleanup_groups", "categories", "zero_budgets"]))
    }

    // MARK: - template_settings, which Actual 27.1.0 reads before moving note templates

    private func databasePath(_ store: BudgetStore, _ root: URL) throws -> URL {
        try BudgetFileManager(rootDirectoryForTesting: root)
            .databasePath(for: #require(store.currentBudgetId))
    }

    /// `template_settings` values sent to other devices, oldest first.
    private func sentTemplateSettings(_ path: URL) throws -> [String] {
        try messageRows(path: path)
            .filter { $0["column"] == "template_settings" }
            .map { $0["value"] }
    }

    @Test func switchingBackToNotesStopsActualMovingTheCategoryAgain() async throws {
        let (store, root) = try await makeStore()
        defer { try? FileManager.default.removeItem(at: root) }
        let path = try databasePath(store, root)
        let template = try GoalTemplateParser.parse("#template 10")

        try await store.saveAutomations(categoryId: "cat_a", templates: [template], cleanup: [], cleanupGroups: [])
        try await store.unmigrateAutomations(categoryId: "cat_a", note: "#template 10")
        try await store.saveAutomations(categoryId: "cat_a", templates: [template], cleanup: [], cleanupGroups: [])

        #expect(try sentTemplateSettings(path) == [
            #"S:{"source": "ui"}"#,
            #"S:{"source": "notes", "autoMigrate": false}"#,
            #"S:{"source": "ui"}"#,
        ])
    }

    @Test func applyingAnEditedNoteKeepsTheOptOutSetInActual() async throws {
        let (store, root) = try await makeStore()
        defer { try? FileManager.default.removeItem(at: root) }
        let path = try databasePath(store, root)
        let optedOut = #"{"source":"notes","autoMigrate":false}"#
        let database = try DatabaseQueue(path: path.path)
        try await database.write {
            try $0.execute(
                sql: "UPDATE categories SET template_settings = ? WHERE id = 'cat_a'",
                arguments: [optedOut]
            )
        }
        try await store.saveNote(id: "cat_a", note: "#template 15")

        #expect(await store.runGoalTemplates(
            month: "2026-09", action: .apply, categoryId: "cat_a"
        ) == .applied(1))

        let stored = try await database.read {
            try String.fetchOne($0, sql: "SELECT template_settings FROM categories WHERE id = 'cat_a'")
        }
        #expect(stored == optedOut)
        #expect(try sentTemplateSettings(path).isEmpty)
        #expect(try messageRows(path: path).contains { $0["column"] == "goal_def" })
    }

    // MARK: - The synced feature flags

    /// A store whose sync client was never configured, so every preference
    /// write throws before it reaches a database. Clean up `url`.
    private func makeStoreWhoseWritesFail() async throws -> (BudgetStore, URL) {
        let (database, url) = try await makeTestDatabase(TestSchema.preferences)
        let store = BudgetStore.previewInstance()
        store.configureForTesting(
            database: database,
            syncClient: SyncClient(serverClient: ActualServerClient(), nodeId: "89e0e8e90b203f9e")
        )
        return (store, url)
    }

    /// The Settings switch follows the tap, not the CRDT write: the flag is
    /// published first, and one toggle sends one notification.
    @Test func enablingGoalTemplatesPublishesTheFlagAndWritesThePreference() async throws {
        let (database, url) = try await makeTestDatabase(
            TestSchema.preferences, TestSchema.messagesCrdt, TestSchema.messagesClock
        )
        defer { cleanup(url) }
        let store = try await makeTestStore(database: database)
        #expect(!store.goalTemplatesEnabled)
        var published: [Bool] = []
        let subscription = store.$goalTemplatesEnabled.dropFirst().sink { published.append($0) }
        defer { subscription.cancel() }

        await store.setGoalTemplatesEnabled(true)

        // The optimistic flip only: one toggle, one notification.
        #expect(published == [true])
        #expect(store.goalTemplatesEnabled)
        let stored = try await DatabaseQueue(path: url.path).read { db in
            try String.fetchOne(
                db, sql: "SELECT value FROM preferences WHERE id = 'flags.goalTemplatesEnabled'"
            )
        }
        #expect(stored == "true")
    }

    /// With goals on, an underfunded goal turns its Available amount orange.
    /// The widgets show that color too, so the switch republishes their
    /// snapshot rather than leaving it for the next data refresh.
    @Test func switchingGoalTemplatesRecolorsTheWidgetAmounts() async throws {
        let (database, url) = try await makeTestDatabase(
            TestSchema.preferences, TestSchema.messagesCrdt, TestSchema.messagesClock
        )
        defer { cleanup(url) }
        let store = try await makeTestStore(database: database)
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("BudgetStoreGoalTemplateTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let snapshots = WidgetSnapshotStore(containerURL: dir)
        store.widgetSnapshotStore = snapshots
        var underfunded = CategoryBudget(
            month: "2026-08", categoryId: "rent", categoryName: "Rent",
            groupId: "g1", groupName: "Bills", groupSortOrder: 0, categorySortOrder: 0,
            budgeted: 5000, spent: 0, available: 5000, carryover: 0
        )
        underfunded.goal = 10000
        underfunded.longGoal = true
        store.widgetBudgetMonth = BudgetMonth(month: "2026-08", categoryBudgets: [underfunded])

        await store.setGoalTemplatesEnabled(true)
        #expect(snapshots.read()?.categories.first?.amountTone == .warning)
        #expect(snapshots.read()?.categories.first?.progress?.state == .goalInProgress)
        #expect(snapshots.read()?.categories.first?.progress?.fill == 0.5)

        await store.setGoalTemplatesEnabled(false)
        #expect(snapshots.read()?.categories.first?.amountTone == .positive)
        #expect(snapshots.read()?.categories.first?.progress?.state == .funded)
    }

    /// A flag the budget gained behind the store's back — a sync pull writes
    /// the row — still reaches the switch. The refresh guard may only skip a
    /// row that a local toggle is about to replace.
    @Test func aRefreshPublishesAFlagChangedBehindTheStore() async throws {
        let (database, url) = try await makeTestDatabase(
            TestSchema.core + [TestSchema.preferences, TestSchema.tags]
        )
        defer { cleanup(url) }
        let store = try await makeTestStore(database: database)
        store.widgetSnapshotStore = nil
        #expect(!store.goalTemplatesEnabled)
        try await DatabaseQueue(path: url.path).write { db in
            try db.execute(
                sql: """
                INSERT OR REPLACE INTO preferences (id, value)
                VALUES ('flags.goalTemplatesEnabled', 'true')
                """
            )
        }

        // Any write that refreshes afterwards; creating a tag is the simplest.
        _ = try await store.createTag(name: "trip")

        #expect(store.goalTemplatesEnabled)
    }

    /// A refresh that reads the `preferences` row while a toggle is still
    /// writing must not publish the old flag over the optimistic value.
    ///
    /// Whichever order the two writes land in, the switch must end up on; if
    /// the guard is dropped and this refresh reads the row first, the stale
    /// `false` wins instead.
    @Test func aRefreshDuringAFlagWriteKeepsTheOptimisticFlag() async throws {
        let (database, url) = try await makeTestDatabase(
            TestSchema.core + [TestSchema.preferences, TestSchema.tags]
        )
        defer { cleanup(url) }
        let store = try await makeTestStore(database: database)
        store.widgetSnapshotStore = nil
        #expect(!store.goalTemplatesEnabled)

        // `createTag` refreshes when it finishes; the flag write is already
        // in flight by then.
        async let flagWrite: Void = store.setGoalTemplatesEnabled(true)
        _ = try await store.createTag(name: "trip")
        await flagWrite

        #expect(store.goalTemplatesEnabled)
    }

    /// A write that committed the row and then failed — saving the sync clock
    /// is what usually throws — leaves the switch on what the budget stored,
    /// not on the rollback. The re-read owns the final value.
    @Test func aFailedWriteThatCommittedTheRowEndsOnTheStoredFlag() async throws {
        let (store, url) = try await makeStoreWhoseWritesFail()
        defer { cleanup(url) }
        try await DatabaseQueue(path: url.path).write { db in
            try db.execute(
                sql: """
                INSERT OR REPLACE INTO preferences (id, value)
                VALUES ('flags.goalTemplatesEnabled', 'true')
                """
            )
        }

        await store.setGoalTemplatesEnabled(true)

        #expect(store.goalTemplatesEnabled)
        #expect(store.error?.hasPrefix("Failed to update goal templates setting:") == true)
    }

    /// A failed write must not leave the switch on a flag the budget never
    /// stored. The published values pin the order the switch sees: on from the
    /// tap, then back off — not merely off at the end, which the old
    /// publish-after-the-write code produced too.
    @Test func failedGoalTemplateWriteShowsTheFlagOnThenRollsItBack() async throws {
        let (store, url) = try await makeStoreWhoseWritesFail()
        defer { cleanup(url) }
        var published: [Bool] = []
        let subscription = store.$goalTemplatesEnabled.dropFirst().sink { published.append($0) }
        defer { subscription.cancel() }

        await store.setGoalTemplatesEnabled(true)

        #expect(published == [true, false])
        #expect(!store.goalTemplatesEnabled)
        #expect(store.error?.hasPrefix("Failed to update goal templates setting:") == true)
    }

    /// The Automations Editor switch underneath it behaves the same way.
    @Test func failedAutomationsWriteShowsTheFlagOnThenRollsItBack() async throws {
        let (store, url) = try await makeStoreWhoseWritesFail()
        defer { cleanup(url) }
        var published: [Bool] = []
        let subscription = store.$goalTemplatesUIEnabled.dropFirst().sink { published.append($0) }
        defer { subscription.cancel() }

        await store.setGoalTemplatesUIEnabled(true)

        #expect(published == [true, false])
        #expect(!store.goalTemplatesUIEnabled)
        #expect(store.error?.hasPrefix("Failed to update automations setting:") == true)
    }
}
