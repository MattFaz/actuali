import Foundation
import GRDB
import Testing
@testable import Actuali

/// End-to-end coverage for editing an existing transfer through
/// `saveTransaction` → `updateTransfer` (GH #104): both legs follow the
/// form's amount/date/notes/cleared, re-targeting moves the partner leg and
/// remaps both transfer payees, and categories survive only on an on-budget
/// leg whose partner account is off-budget.
@MainActor
struct BudgetStoreUpdateTransferTests {
    /// Four accounts with the transfer payees Actual maintains for them.
    private func makeDatabase() async throws -> (BudgetDatabase, URL) {
        try await makeTestDatabase(TestSchema.core + ["""
        INSERT INTO accounts (id, name, offbudget) VALUES
            ('acct-checking',  'Checking',  0),
            ('acct-savings',   'Savings',   0),
            ('acct-brokerage', 'Brokerage', 1),
            ('acct-card',      'Card',      0);

        INSERT INTO payees (id, name, transfer_acct) VALUES
            ('payee-checking',  NULL, 'acct-checking'),
            ('payee-savings',   NULL, 'acct-savings'),
            ('payee-brokerage', NULL, 'acct-brokerage'),
            ('payee-card',      NULL, 'acct-card');

        INSERT INTO payee_mapping (id, targetId) VALUES
            ('payee-checking',  'payee-checking'),
            ('payee-savings',   'payee-savings'),
            ('payee-brokerage', 'payee-brokerage'),
            ('payee-card',      'payee-card');
        """])
    }

    /// The accounts and transfer payees mirrored into the in-memory caches
    /// `updateTransfer` reads (`accounts` for the off-budget rule, `payees`
    /// for payee lookup).
    private func makeStore(database: BudgetDatabase) async throws -> BudgetStore {
        let store = try await makeTestStore(database: database)
        store.accounts = [
            Account(id: "acct-checking", name: "Checking", type: .checking,
                    offBudget: false, closed: false, sortOrder: 0, balance: 0),
            Account(id: "acct-savings", name: "Savings", type: .savings,
                    offBudget: false, closed: false, sortOrder: 1, balance: 0),
            Account(id: "acct-brokerage", name: "Brokerage", type: .investment,
                    offBudget: true, closed: false, sortOrder: 2, balance: 0),
            Account(id: "acct-card", name: "Card", type: .credit,
                    offBudget: false, closed: false, sortOrder: 3, balance: 0),
        ]
        store.payees = [
            Payee(id: "payee-checking", name: "", transferAccountId: "acct-checking", tombstone: false),
            Payee(id: "payee-savings", name: "", transferAccountId: "acct-savings", tombstone: false),
            Payee(id: "payee-brokerage", name: "", transferAccountId: "acct-brokerage", tombstone: false),
            Payee(id: "payee-card", name: "", transferAccountId: "acct-card", tombstone: false),
        ]
        return store
    }

    /// Seed both legs of a Checking → Savings transfer for $25.00.
    private func seedTransfer(into database: BudgetDatabase,
                              sourceCategoryId: String? = nil,
                              sourceNotes: String? = nil,
                              targetNotes: String? = nil) throws -> (source: Transaction, target: Transaction) {
        let source = Transaction(
            id: "leg-out", accountId: "acct-checking", date: 20_260_610, amount: -2500,
            payeeId: "payee-savings", payeeName: nil, categoryId: sourceCategoryId,
            categoryName: nil, notes: sourceNotes, cleared: false, reconciled: false,
            transferId: "leg-in", isParent: false, parentId: nil, tombstone: false,
            sortOrder: 1000, importedPayee: nil
        )
        let target = Transaction(
            id: "leg-in", accountId: "acct-savings", date: 20_260_610, amount: 2500,
            payeeId: "payee-checking", payeeName: nil, categoryId: nil,
            categoryName: nil, notes: targetNotes, cleared: false, reconciled: false,
            transferId: "leg-out", isParent: false, parentId: nil, tombstone: false,
            sortOrder: 1000, importedPayee: nil
        )
        try database.insertTransaction(source)
        try database.insertTransaction(target)
        return (source, target)
    }

    private func form(
        accountId: String = "acct-checking",
        amount: String = "25.00",
        transferToAccountId: String? = "acct-savings",
        categoryId: String? = nil,
        notes: String = "",
        cleared: Bool = false,
        openedLegIsSource: Bool = true
    ) -> BudgetStore.TransactionForm {
        BudgetStore.TransactionForm(
            accountId: accountId,
            type: .transfer,
            amount: amount,
            payeeName: "",
            transferToAccountId: transferToAccountId,
            categoryId: categoryId,
            notes: notes,
            date: Transaction.date(fromYYYYMMDD: 20_260_715),
            cleared: cleared,
            transferOpenedLegIsSource: openedLegIsSource
        )
    }

    private func rows(path: URL) throws -> [String: Row] {
        let queue = try DatabaseQueue(path: path.path)
        let all = try queue.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM transactions")
        }
        return Dictionary(uniqueKeysWithValues: all.map { ($0["id"] as String, $0) })
    }

    @Test func editingATransferUpdatesBothLegs() async throws {
        let (database, path) = try await makeDatabase()
        defer { cleanup(path) }
        let store = try await makeStore(database: database)
        let (source, _) = try seedTransfer(into: database)

        var edit = form(amount: "40.00", notes: "moved more")
        edit.cleared = true
        try await store.saveTransaction(edit, editing: source)

        let byId = try rows(path: path)
        let out = try #require(byId["leg-out"])
        let inn = try #require(byId["leg-in"])
        #expect(out["amount"] == -4000)
        #expect(inn["amount"] == 4000)
        #expect(out["date"] == 20_260_715)
        #expect(inn["date"] == 20_260_715)
        #expect(out["notes"] == "moved more")
        #expect(inn["notes"] == "moved more")
        #expect(out["cleared"] == 1)
        #expect(inn["cleared"] == 1)
        // The pair link and transfer payees are untouched.
        #expect(out["transferred_id"] == "leg-in")
        #expect(inn["transferred_id"] == "leg-out")
        #expect(out["description"] == "payee-savings")
        #expect(inn["description"] == "payee-checking")
    }

    @Test(arguments: [true, false])
    func aNewTransferKeepsTheReceiptOnTheEnteredLeg(openedLegIsSource: Bool) async throws {
        let (database, path) = try await makeDatabase()
        defer { cleanup(path) }
        let store = try await makeStore(database: database)
        let notes = "Gift\n" + PurchaseDetailsTests.taggedBlock

        try await store.createTransfer(
            fromAccountId: "acct-checking", toAccountId: "acct-savings", amountCents: 2500,
            date: 20_260_610, notes: notes, cleared: false, openedLegIsSource: openedLegIsSource
        )

        let legs = try rows(path: path).values
        let source = try #require(legs.first { $0["acct"] as String == "acct-checking" })
        let target = try #require(legs.first { $0["acct"] as String == "acct-savings" })
        #expect(source["notes"] == (openedLegIsSource ? notes : "Gift"))
        #expect(target["notes"] == (openedLegIsSource ? "Gift" : notes))
    }

    @Test func editingATransferKeepsEachLegsOwnPurchaseDetails() async throws {
        let (database, path) = try await makeDatabase()
        defer { cleanup(path) }
        let store = try await makeStore(database: database)
        let outBlock = PurchaseDetailsTests.taggedBlock
        let inBlock = PurchaseDetailsTests.block(#"{"v":1,"orders":[]}"#)
        let (_, target) = try seedTransfer(
            into: database, sourceNotes: "Old\n" + outBlock, targetNotes: "Old\n" + inBlock
        )

        // Opened on the target leg, so a swapped notes ternary would cross the blocks.
        try await store.saveTransaction(
            form(notes: "New\n" + inBlock, openedLegIsSource: false), editing: target
        )

        let byId = try rows(path: path)
        #expect(try #require(byId["leg-out"])["notes"] == "New\n" + outBlock)
        #expect(try #require(byId["leg-in"])["notes"] == "New\n" + inBlock)
    }

    @Test func retargetingATransferMovesThePartnerLegAndRemapsPayees() async throws {
        let (database, path) = try await makeDatabase()
        defer { cleanup(path) }
        let store = try await makeStore(database: database)
        let (source, _) = try seedTransfer(into: database)

        try await store.saveTransaction(
            form(transferToAccountId: "acct-brokerage"), editing: source
        )

        let byId = try rows(path: path)
        let out = try #require(byId["leg-out"])
        let inn = try #require(byId["leg-in"])
        // The receiving leg moved to the new account, and each leg's payee
        // now points at the other side's transfer payee.
        #expect(inn["acct"] == "acct-brokerage")
        #expect(out["acct"] == "acct-checking")
        #expect(out["description"] == "payee-brokerage")
        #expect(inn["description"] == "payee-checking")
    }

    @Test func editingTheDestinationLegUpdatesThePairToo() async throws {
        let (database, path) = try await makeDatabase()
        defer { cleanup(path) }
        let store = try await makeStore(database: database)
        let (_, target) = try seedTransfer(into: database)

        // The user opened the +$25.00 leg in Savings; the form still speaks
        // in From/To (Checking → Savings).
        try await store.saveTransaction(form(amount: "10.00", openedLegIsSource: false), editing: target)

        let byId = try rows(path: path)
        #expect(try #require(byId["leg-out"])["amount"] == -1000)
        #expect(try #require(byId["leg-in"])["amount"] == 1000)
    }

    /// Columns with a CRDT message for `row`, to show what a save wrote.
    private func messagedColumns(_ database: BudgetDatabase, row: String) async throws -> Set<String> {
        try await database.dbQueueForTesting.read { db in
            try Set(String.fetchAll(db, sql: "SELECT column FROM messages_crdt WHERE row = ?", arguments: [row]))
        }
    }

    /// Flipping the sign reverses the transfer (GH #844). As in Actual, each
    /// leg stays in its own account with its payee, and only the amounts swap.
    @Test(arguments: ["leg-out", "leg-in"])
    func reversingATransferFlipsBothLegsInPlace(openedLeg: String) async throws {
        let (database, path) = try await makeDatabase()
        defer { cleanup(path) }
        let store = try await makeStore(database: database)
        let (source, target) = try seedTransfer(into: database)
        let opened = openedLeg == source.id ? source : target

        // The form now reads Savings → Checking, whichever leg was opened.
        try await store.saveTransaction(
            form(accountId: "acct-savings", transferToAccountId: "acct-checking",
                 openedLegIsSource: opened.id == target.id),
            editing: opened
        )

        let byId = try rows(path: path)
        let out = try #require(byId["leg-out"])
        let inn = try #require(byId["leg-in"])
        #expect(out["acct"] == "acct-checking")
        #expect(inn["acct"] == "acct-savings")
        #expect(out["amount"] == 2500)
        #expect(inn["amount"] == -2500)
        #expect(out["description"] == "payee-savings")
        #expect(inn["description"] == "payee-checking")
        #expect(try await messagedColumns(database, row: "leg-out") == ["amount", "date"])
        #expect(try await messagedColumns(database, row: "leg-in") == ["amount", "date"])
    }

    /// Moving both ends and flipping the sign leaves no old account to match,
    /// so the opened row's side comes from the form: it lands in the form's
    /// account, not the partner's.
    @Test func reversingWhileMovingBothAccountsKeepsTheOpenedRowInTheFormsAccount() async throws {
        let (database, path) = try await makeDatabase()
        defer { cleanup(path) }
        let store = try await makeStore(database: database)
        let (source, _) = try seedTransfer(into: database)

        // Opened the Checking leg, set its account to Brokerage and the
        // partner to Card, then flipped: Card → Brokerage.
        try await store.saveTransaction(
            form(accountId: "acct-card", transferToAccountId: "acct-brokerage", openedLegIsSource: false),
            editing: source
        )

        let byId = try rows(path: path)
        let out = try #require(byId["leg-out"])
        let inn = try #require(byId["leg-in"])
        #expect(out["acct"] == "acct-brokerage")
        #expect(out["amount"] == 2500)
        #expect(out["description"] == "payee-card")
        #expect(inn["acct"] == "acct-card")
        #expect(inn["amount"] == -2500)
        #expect(inn["description"] == "payee-brokerage")
    }

    @Test func categoryIsClearedWhenBothAccountsAreOnBudget() async throws {
        let (database, path) = try await makeDatabase()
        defer { cleanup(path) }
        let store = try await makeStore(database: database)
        // A stray category on an on-budget↔on-budget transfer (the bug this
        // fixes let users set one) is stripped on the next save.
        let (source, _) = try seedTransfer(into: database, sourceCategoryId: "cat-food")

        var edit = form()
        edit.categoryId = "cat-food"
        try await store.saveTransaction(edit, editing: source)

        let byId = try rows(path: path)
        #expect(try #require(byId["leg-out"])["category"] == nil)
        #expect(try #require(byId["leg-in"])["category"] == nil)
    }

    @Test func categorySurvivesOnTheOnBudgetLegOfAnOffBudgetTransfer() async throws {
        let (database, path) = try await makeDatabase()
        defer { cleanup(path) }
        let store = try await makeStore(database: database)
        let (source, _) = try seedTransfer(into: database)

        // Re-target to the off-budget Brokerage and categorize the edited
        // (on-budget) leg — money leaving the budget still needs a category.
        var edit = form(transferToAccountId: "acct-brokerage")
        edit.categoryId = "cat-investing"
        try await store.saveTransaction(edit, editing: source)

        let byId = try rows(path: path)
        #expect(try #require(byId["leg-out"])["category"] == "cat-investing")
        #expect(try #require(byId["leg-in"])["category"] == nil)
    }

    @Test func missingPartnerLegIsRefusedAndLeavesTheRowIntact() async throws {
        let (database, path) = try await makeDatabase()
        defer { cleanup(path) }
        let store = try await makeStore(database: database)

        let dangling = Transaction(
            id: "leg-out", accountId: "acct-checking", date: 20_260_610, amount: -2500,
            payeeId: "payee-savings", payeeName: nil, categoryId: nil,
            categoryName: nil, notes: nil, cleared: false, reconciled: false,
            transferId: "leg-gone", isParent: false, parentId: nil, tombstone: false,
            sortOrder: 1000, importedPayee: nil
        )
        try database.insertTransaction(dangling)

        await #expect(throws: BudgetStoreError.transferPartnerMissing) {
            try await store.saveTransaction(self.form(amount: "40.00"), editing: dangling)
        }

        let byId = try rows(path: path)
        #expect(try #require(byId["leg-out"])["amount"] == -2500)
    }
}
