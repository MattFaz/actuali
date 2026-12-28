import Foundation
import Testing
@testable import Actuali

@MainActor
struct BudgetStoreStatementReconcileTests {
    private func makeStore() async throws -> (BudgetStore, BudgetDatabase, URL) {
        let (database, tempURL) = try await makeTestDatabase(TestSchema.core + ["""
        INSERT INTO accounts (id, name, offbudget, closed, sort_order, tombstone) VALUES
            ('acct-1', 'Checking', 0, 0, 1, 0);
        """])
        let store = BudgetStore.previewInstance()
        let syncClient = try await makeTestSyncClient(database: database)
        store.configureForTesting(database: database, syncClient: syncClient)
        store.accounts = try await database.fetchAccounts()
        store.payees = try await database.fetchPayees()
        return (store, database, tempURL)
    }

    private func makeTx(
        _ id: String,
        date: Int,
        amount: Int,
        payee: String? = nil,
        cleared: Bool = false,
        reconciled: Bool = false
    ) -> Transaction {
        Transaction(
            id: id,
            accountId: "acct-1",
            date: date,
            amount: amount,
            payeeId: nil,
            payeeName: payee,
            categoryId: nil,
            categoryName: nil,
            notes: nil,
            cleared: cleared,
            reconciled: reconciled,
            transferId: nil,
            isParent: false,
            parentId: nil,
            tombstone: false,
            sortOrder: 100
        )
    }

    private func stored(_ database: BudgetDatabase, _ id: String) async throws -> Transaction? {
        try await database.fetchTransactions(limit: 1000).first { $0.id == id }
    }

    @Test func appliesDraftAndLeavesReconciledRowsAlone() async throws {
        let (store, database, tempURL) = try await makeStore()
        defer { try? FileManager.default.removeItem(at: tempURL) }

        let openRow = makeTx("open", date: 20_260_410, amount: -1000, payee: "Coffee")
        let lockedRow = makeTx("locked", date: 20_260_411, amount: -2000, payee: "Rent", cleared: true, reconciled: true)
        let extraRow = makeTx("extra", date: 20_260_412, amount: -500, payee: "Duplicate")
        try await store.createTransaction(openRow)
        try await store.createTransaction(lockedRow)
        try await store.createTransaction(extraRow)

        let doc = StatementDocument(
            periodStart: 20_260_401,
            periodEnd: 20_260_430,
            openingBalanceCents: nil,
            closingBalanceCents: nil,
            isCreditCard: false,
            lines: [
                StatementLine(id: "s1", date: 20_260_409, amountCents: -1000, payee: "Coffee", rawDescription: "COFFEE SHOP"),
                StatementLine(id: "s2", date: 20_260_411, amountCents: -2000, payee: "Rent", rawDescription: "RENT"),
                StatementLine(id: "s3", date: 20_260_415, amountCents: -750, payee: "Bakery", rawDescription: "BAKERY #123"),
            ],
            validation: StatementValidation(status: .passed, order: .ascending, checked: 1, matched: 1, issues: [])
        )

        var draft = StatementReconcileDraft(
            statement: doc,
            existingTransactions: [openRow, lockedRow, extraRow]
        )
        draft.lockReconciled = true
        draft.useStatementDates = true
        draft.rebuildMatches()
        draft.missingOnStatement[0].action = .delete

        let result = try await store.applyStatementReconciliation(accountId: "acct-1", draft: draft)
        #expect(result == BudgetStore.StatementApplyResult(updated: 1, added: 1, deleted: 1))

        let savedOpen = try await stored(database, "open")
        #expect(savedOpen?.cleared == true)
        #expect(savedOpen?.reconciled == true)
        #expect(savedOpen?.date == 20_260_409)

        let savedLocked = try await stored(database, "locked")
        #expect(savedLocked?.cleared == true)
        #expect(savedLocked?.reconciled == true)
        #expect(savedLocked?.date == 20_260_411)

        #expect(try await stored(database, "extra") == nil)

        let all = try await database.fetchTransactions(accountId: "acct-1", limit: 100)
        let added = all.first { $0.amount == -750 }
        #expect(added?.cleared == true)
        #expect(added?.reconciled == true)
        #expect(added?.notes == "BAKERY ##123")
    }

    @Test func lockReconciledOffClearsWithoutLocking() async throws {
        let (store, database, tempURL) = try await makeStore()
        defer { try? FileManager.default.removeItem(at: tempURL) }

        let openRow = makeTx("open", date: 20_260_410, amount: -1000, payee: "Tea")
        try await store.createTransaction(openRow)

        let doc = StatementDocument(
            periodStart: 20_260_401,
            periodEnd: 20_260_430,
            openingBalanceCents: nil,
            closingBalanceCents: nil,
            isCreditCard: false,
            lines: [
                StatementLine(id: "s1", date: 20_260_410, amountCents: -1000, payee: "Tea", rawDescription: "TEA"),
                StatementLine(id: "s2", date: 20_260_412, amountCents: -300, payee: "Snack", rawDescription: "SNACK"),
            ],
            validation: StatementValidation(status: .passed, order: .ascending, checked: 1, matched: 1, issues: [])
        )

        var draft = StatementReconcileDraft(statement: doc, existingTransactions: [openRow])
        draft.lockReconciled = false
        draft.rebuildMatches()

        let result = try await store.applyStatementReconciliation(accountId: "acct-1", draft: draft)
        #expect(result == BudgetStore.StatementApplyResult(updated: 1, added: 1, deleted: 0))

        let savedOpen = try await stored(database, "open")
        #expect(savedOpen?.cleared == true)
        #expect(savedOpen?.reconciled == false)

        let all = try await database.fetchTransactions(accountId: "acct-1", limit: 100)
        let added = all.first { $0.amount == -300 }
        #expect(added?.cleared == true)
        #expect(added?.reconciled == false)
    }

    @Test func skipsDeleteOnAlreadyReconciledRow() async throws {
        let (store, database, tempURL) = try await makeStore()
        defer { try? FileManager.default.removeItem(at: tempURL) }

        let lockedRow = makeTx("locked", date: 20_260_410, amount: -1000, payee: "Fee", cleared: true, reconciled: true)
        try await store.createTransaction(lockedRow)

        let doc = StatementDocument(
            periodStart: 20_260_401,
            periodEnd: 20_260_430,
            openingBalanceCents: nil,
            closingBalanceCents: nil,
            isCreditCard: false,
            lines: [],
            validation: StatementValidation(status: .skipped, order: nil, checked: 0, matched: 0, issues: [])
        )

        var draft = StatementReconcileDraft(statement: doc, existingTransactions: [lockedRow])
        draft.rebuildMatches()
        draft.missingOnStatement[0].action = .delete

        let result = try await store.applyStatementReconciliation(accountId: "acct-1", draft: draft)
        #expect(result == BudgetStore.StatementApplyResult(updated: 0, added: 0, deleted: 0))
        #expect(try await stored(database, "locked") != nil)
    }

    @Test func useStatementDatesDoesNotSplitTransferLegDate() async throws {
        let (store, database, tempURL) = try await makeStore()
        defer { try? FileManager.default.removeItem(at: tempURL) }

        var leg = makeTx("transfer-leg", date: 20_260_410, amount: -5000, payee: "Card Payment")
        leg.transferId = "partner-leg"
        try await store.createTransaction(leg)

        let doc = StatementDocument(
            periodStart: 20_260_401,
            periodEnd: 20_260_430,
            openingBalanceCents: nil,
            closingBalanceCents: nil,
            isCreditCard: false,
            lines: [
                StatementLine(id: "s1", date: 20_260_412, amountCents: -5000, payee: "Card Payment", rawDescription: "CARD PMT"),
            ],
            validation: StatementValidation(status: .passed, order: .ascending, checked: 1, matched: 1, issues: [])
        )

        var draft = StatementReconcileDraft(statement: doc, existingTransactions: [leg])
        draft.useStatementDates = true
        draft.lockReconciled = false
        draft.rebuildMatches()

        let result = try await store.applyStatementReconciliation(accountId: "acct-1", draft: draft)
        #expect(result == BudgetStore.StatementApplyResult(updated: 1, added: 0, deleted: 0))

        let saved = try await stored(database, "transfer-leg")
        #expect(saved?.cleared == true)
        #expect(saved?.date == 20_260_410)
    }

    @Test func countsOnlyRowsThatWereReallyAdded() async throws {
        let (store, _, tempURL) = try await makeStore()
        defer { try? FileManager.default.removeItem(at: tempURL) }

        // Two applies of one draft: the bank reference stops the second copy.
        var draft = StatementReconcileDraft(statement: StatementDocument(
            periodStart: 20_260_401,
            periodEnd: 20_260_430,
            openingBalanceCents: nil,
            closingBalanceCents: nil,
            isCreditCard: false,
            lines: [StatementLine(
                id: "s1", date: 20_260_410, amountCents: -1000,
                payee: "Tea", rawDescription: "TEA", reference: "412345678901"
            )],
            validation: StatementValidation(status: .passed, order: .ascending, checked: 1, matched: 1, issues: [])
        ), existingTransactions: [])
        draft.rebuildMatches()

        #expect(try await store.applyStatementReconciliation(accountId: "acct-1", draft: draft).added == 1)
        #expect(try await store.applyStatementReconciliation(accountId: "acct-1", draft: draft).added == 0)
    }
}
