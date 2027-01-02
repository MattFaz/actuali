import Foundation
import GRDB
import Testing
@testable import Actuali

@MainActor
struct BudgetStoreTransferBudgetTests {
    /// Two expense categories so there's something to move money between.
    private func makeDatabase() async throws -> (BudgetDatabase, URL) {
        try await makeTestDatabase(TestSchema.core + [TestSchema.zeroBudgets, """
        INSERT INTO category_groups (id, name) VALUES ('grp-1', 'Daily');
        INSERT INTO categories (id, name, cat_group) VALUES ('cat-groceries', 'Groceries', 'grp-1');
        INSERT INTO categories (id, name, cat_group) VALUES ('cat-dining', 'Dining Out', 'grp-1');
        INSERT INTO category_mapping (id, transferId) VALUES ('cat-groceries', 'cat-groceries');
        INSERT INTO category_mapping (id, transferId) VALUES ('cat-dining', 'cat-dining');
        INSERT INTO accounts (id, name, offbudget) VALUES ('acct-1', 'Checking', 0);
        INSERT INTO zero_budgets (id, month, category, amount) VALUES ('202607-cat-groceries', 202607, 'cat-groceries', 5000);
        INSERT INTO zero_budgets (id, month, category, amount) VALUES ('202607-cat-dining', 202607, 'cat-dining', 1000);
        """])
    }

    @Test func transferMovesFundsAndRefreshesMonth() async throws {
        let (database, path) = try await makeDatabase()
        defer { cleanup(path) }
        let store = try await makeTestStore(database: database)

        try await store.transferBudget(
            month: "2026-07",
            fromCategoryId: "cat-groceries",
            toCategoryId: "cat-dining",
            amountCents: 2000
        )

        // The published month must reflect both sides without a manual refresh.
        let month = try #require(store.currentBudgetMonth)
        #expect(month.month == "2026-07")
        let groceries = try #require(month.categoryBudgets.first { $0.categoryId == "cat-groceries" })
        let dining = try #require(month.categoryBudgets.first { $0.categoryId == "cat-dining" })
        #expect(groceries.budgeted == 3000)
        #expect(dining.budgeted == 3000)
    }

    /// Covering from "To Budget" (nil source) only raises the destination's
    /// budgeted amount — the unallocated figure recomputes on its own.
    @Test func coverFromToBudgetIncreasesOnlyDestination() async throws {
        let (database, path) = try await makeDatabase()
        defer { cleanup(path) }
        let store = try await makeTestStore(database: database)

        try await store.transferBudget(
            month: "2026-07",
            fromCategoryId: nil,
            toCategoryId: "cat-dining",
            amountCents: 1500
        )

        let month = try #require(store.currentBudgetMonth)
        let groceries = try #require(month.categoryBudgets.first { $0.categoryId == "cat-groceries" })
        let dining = try #require(month.categoryBudgets.first { $0.categoryId == "cat-dining" })
        #expect(groceries.budgeted == 5000)
        #expect(dining.budgeted == 2500)
    }

    // MARK: - Month note (GH #568)

    /// A store whose file can hold notes, with the category names loaded.
    private func makeNotedStore(notes: String? = nil) async throws -> (BudgetStore, URL) {
        let (database, path) = try await makeDatabase()
        try await database.dbQueueForTesting.write { db in
            try db.execute(sql: TestSchema.notes)
            if let notes {
                try db.execute(sql: "INSERT INTO notes (id, note) VALUES ('budget-2026-07', ?)", arguments: [notes])
            }
        }
        let store = try await makeTestStore(database: database)
        store.categoryGroups = [CategoryGroup(
            id: "grp-1", name: "Daily", isIncome: false, hidden: false, sortOrder: 0,
            categories: [("cat-groceries", "Groceries"), ("cat-dining", "Dining Out")].map { id, name in
                Category(id: id, name: name, groupId: "grp-1", isIncome: false, hidden: false, sortOrder: 0)
            }
        )]
        return (store, path)
    }

    private func monthNote(_ store: BudgetStore) async -> String {
        await store.fetchNote(id: EntityNote.monthNoteId("2026-07")).text
    }

    private func line(_ move: String) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "MMMM dd"
        return "- Reassigned \(move) on \(formatter.string(from: Date()))"
    }

    /// Each move adds one line below what the note already says, and goes out
    /// with the two cells so Actual gets it too.
    @Test func notedMovesAddLinesToTheMonthNote() async throws {
        let (store, path) = try await makeNotedStore(notes: "Car rego due")
        defer { cleanup(path) }
        let version = store.dataVersion

        try await store.transferBudget(
            month: "2026-07", fromCategoryId: "cat-groceries", toCategoryId: "cat-dining",
            amountCents: 2000, notedMove: .transfer
        )
        #expect(await monthNote(store) == "Car rego due\n" + line("20.00 from Groceries → Dining Out"))
        // The open budget screen rereads the note on a new data version.
        #expect(store.dataVersion > version)

        try await store.transferBudget(
            month: "2026-07", fromCategoryId: nil, toCategoryId: "cat-dining",
            amountCents: 150, notedMove: .cover
        )
        let note = await monthNote(store)
        #expect(note.split(separator: "\n").map(String.init) == [
            "Car rego due",
            line("20.00 from Groceries → Dining Out"),
            line("1.50 from To Budget → Dining Out"),
        ])

        let sent = try messageRows(path: path).filter { $0["dataset"] == "notes" }
        #expect(sent.count == 2)
        #expect(sent.allSatisfy { $0["row"] == "budget-2026-07" && $0["column"] == "note" })
        #expect(sent.contains { $0["value"] == "S:\(note)" })
    }

    /// With no category on the receiving side, Actual names the pool by what
    /// the move does: it covers an overbudgeted month or gives money back.
    @Test(arguments: [
        (BudgetStore.NotedBudgetMove.cover, "Overbudgeted"),
        (.transfer, "To Budget"),
    ])
    func toBudgetIsNamedByTheMove(move: BudgetStore.NotedBudgetMove, pool: String) async throws {
        let (store, path) = try await makeNotedStore()
        defer { cleanup(path) }

        try await store.transferBudget(
            month: "2026-07", fromCategoryId: "cat-groceries", toCategoryId: nil,
            amountCents: 2000, notedMove: move
        )

        #expect(await monthNote(store) == line("20.00 from Groceries → \(pool)"))
    }

    /// The amount is Actual's bare number: its separators, no symbol, and the
    /// currency's own decimals.
    @Test(arguments: [
        ("EUR", ActualNumberFormat.dotComma, "1.234,00"),
        ("JPY", .commaDot, "1,234"),
        ("", .spaceComma, "1\u{202F}234,00"),
    ])
    func noteAmountFollowsActualsNumberFormat(currency: String, format: ActualNumberFormat, amount: String) async throws {
        let (store, path) = try await makeNotedStore()
        defer { cleanup(path) }
        store.currencyCode = currency
        store.numberFormat = format

        try await store.transferBudget(
            month: "2026-07", fromCategoryId: "cat-groceries", toCategoryId: "cat-dining",
            amountCents: 123_400, notedMove: .transfer
        )

        #expect(await monthNote(store) == line("\(amount) from Groceries → Dining Out"))
    }

    @Test func unnotedMoveLeavesTheMonthNoteAlone() async throws {
        let (store, path) = try await makeNotedStore(notes: "Car rego due")
        defer { cleanup(path) }

        try await store.transferBudget(
            month: "2026-07", fromCategoryId: nil, toCategoryId: "cat-dining", amountCents: 1500
        )

        #expect(await monthNote(store) == "Car rego due")
        #expect(try messageRows(path: path).allSatisfy { $0["dataset"] == "zero_budgets" })
    }

    /// A file without the `notes` table still moves the money.
    @Test func notedMoveWithoutNotesTableStillMovesTheMoney() async throws {
        let (database, path) = try await makeDatabase()
        defer { cleanup(path) }
        let store = try await makeTestStore(database: database)
        store.categoryGroups = [CategoryGroup(
            id: "grp-1", name: "Daily", isIncome: false, hidden: false, sortOrder: 0,
            categories: [Category(id: "cat-groceries", name: "Groceries", groupId: "grp-1", isIncome: false, hidden: false, sortOrder: 0)]
        )]

        try await store.transferBudget(
            month: "2026-07", fromCategoryId: "cat-groceries", toCategoryId: nil,
            amountCents: 2000, notedMove: .transfer
        )

        let month = try #require(store.currentBudgetMonth)
        #expect(month.categoryBudgets.first { $0.categoryId == "cat-groceries" }?.budgeted == 3000)
        #expect(try messageRows(path: path).allSatisfy { $0["dataset"] == "zero_budgets" })
    }

    @Test func rejectsNonPositiveAmount() async throws {
        let (database, path) = try await makeDatabase()
        defer { cleanup(path) }
        let store = try await makeTestStore(database: database)

        await #expect(throws: BudgetStoreError.transferAmountNotPositive) {
            try await store.transferBudget(
                month: "2026-07",
                fromCategoryId: "cat-groceries",
                toCategoryId: "cat-dining",
                amountCents: 0
            )
        }
    }

    @Test func rejectsSameSourceAndDestination() async throws {
        let (database, path) = try await makeDatabase()
        defer { cleanup(path) }
        let store = try await makeTestStore(database: database)

        await #expect(throws: BudgetStoreError.transferCategoriesMatch) {
            try await store.transferBudget(
                month: "2026-07",
                fromCategoryId: "cat-groceries",
                toCategoryId: "cat-groceries",
                amountCents: 100
            )
        }
    }

    /// Both endpoints as "To Budget" is a no-op request, caught by the same
    /// source-equals-destination guard (nil == nil).
    @Test func rejectsToBudgetOnBothSides() async throws {
        let (database, path) = try await makeDatabase()
        defer { cleanup(path) }
        let store = try await makeTestStore(database: database)

        await #expect(throws: BudgetStoreError.transferCategoriesMatch) {
            try await store.transferBudget(
                month: "2026-07",
                fromCategoryId: nil,
                toCategoryId: nil,
                amountCents: 100
            )
        }
    }

    @Test func withoutSyncClientThrowsSyncNotConfigured() async throws {
        let store = BudgetStore.previewInstance()

        await #expect(throws: BudgetStoreError.syncNotConfigured) {
            try await store.transferBudget(
                month: "2026-07",
                fromCategoryId: "cat-1",
                toCategoryId: "cat-2",
                amountCents: 100
            )
        }
    }
}
