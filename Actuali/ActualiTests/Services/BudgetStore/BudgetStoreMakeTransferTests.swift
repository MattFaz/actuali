import Foundation
import GRDB
import Testing
@testable import Actuali

@MainActor
struct BudgetStoreMakeTransferTests {
    private func makeFixture() async throws -> (BudgetStore, BudgetDatabase, URL) {
        let (database, path) = try await makeTestDatabase(TestSchema.core + ["""
        INSERT INTO accounts (id, name, offbudget) VALUES
            ('acct-checking', 'Checking', 0),
            ('acct-card', 'Card', 0),
            ('acct-brokerage', 'Brokerage', 1);

        INSERT INTO payees (id, name, transfer_acct) VALUES
            ('payee-checking', NULL, 'acct-checking'),
            ('payee-card', NULL, 'acct-card'),
            ('payee-brokerage', NULL, 'acct-brokerage'),
            ('payee-bank', 'BANK', NULL);

        INSERT INTO payee_mapping (id, targetId) VALUES
            ('payee-checking', 'payee-checking'),
            ('payee-card', 'payee-card'),
            ('payee-brokerage', 'payee-brokerage'),
            ('payee-bank', 'payee-bank');
        """])
        let store = try await makeTestStore(database: database)
        store.accounts = [
            Account(id: "acct-checking", name: "Checking", type: .checking,
                    offBudget: false, closed: false, sortOrder: 0, balance: 0),
            Account(id: "acct-card", name: "Card", type: .credit,
                    offBudget: false, closed: false, sortOrder: 1, balance: 0),
            Account(id: "acct-brokerage", name: "Brokerage", type: .investment,
                    offBudget: true, closed: false, sortOrder: 2, balance: 0),
        ]
        store.payees = [
            Payee(id: "payee-checking", name: "", transferAccountId: "acct-checking", tombstone: false),
            Payee(id: "payee-card", name: "", transferAccountId: "acct-card", tombstone: false),
            Payee(id: "payee-brokerage", name: "", transferAccountId: "acct-brokerage", tombstone: false),
            Payee(id: "payee-bank", name: "BANK", transferAccountId: nil, tombstone: false),
        ]
        return (store, database, path)
    }

    private func transaction(
        id: String,
        accountId: String,
        date: Int,
        amount: Int,
        categoryId: String?,
        notes: String,
        cleared: Bool,
        reconciled: Bool
    ) -> Transaction {
        Transaction(
            id: id, accountId: accountId, date: date, amount: amount,
            payeeId: "payee-bank", payeeName: "BANK", categoryId: categoryId,
            categoryName: nil, notes: notes, cleared: cleared, reconciled: reconciled,
            transferId: nil, isParent: false, parentId: nil, tombstone: false,
            sortOrder: 1000, importedPayee: "RAW \(id)"
        )
    }

    private func rows(path: URL) throws -> [Row] {
        let queue = try DatabaseQueue(path: path.path)
        return try queue.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM transactions")
        }
    }

    @Test func eligibilityRequiresDifferentAccountsAndEqualOppositeAmounts() {
        let checking = transaction(
            id: "tx-checking", accountId: "acct-checking", date: 20_261_210,
            amount: -6703, categoryId: nil, notes: "Payment", cleared: true, reconciled: false
        )
        let card = transaction(
            id: "tx-card", accountId: "acct-card", date: 20_261_211,
            amount: 6703, categoryId: nil, notes: "Payment", cleared: false, reconciled: true
        )
        #expect(TransactionBulkEdit.canMakeTransfer(checking, card))
        #expect(TransactionBulkEdit.requiresReconciledConfirmation([checking, card]))

        var unreconciledCard = card
        unreconciledCard.reconciled = false
        #expect(!TransactionBulkEdit.requiresReconciledConfirmation([checking, unreconciledCard]))

        var sameSign = card
        sameSign.amount = -6703
        #expect(!TransactionBulkEdit.canMakeTransfer(checking, sameSign))

        var mismatchedAmount = card
        mismatchedAmount.amount = 6704
        #expect(!TransactionBulkEdit.canMakeTransfer(checking, mismatchedAmount))

        var sameAccount = card
        sameAccount.accountId = checking.accountId
        #expect(!TransactionBulkEdit.canMakeTransfer(checking, sameAccount))

        var zeroAmount = card
        zeroAmount.amount = 0
        #expect(!TransactionBulkEdit.canMakeTransfer(checking, zeroAmount))

        var alreadyLinked = card
        alreadyLinked.transferId = "tx-existing"
        #expect(!TransactionBulkEdit.canMakeTransfer(checking, alreadyLinked))

        // A rule can give an imported row a transfer payee without a partner.
        var oneLegged = card
        oneLegged.transferAcct = "acct-checking"
        #expect(TransactionBulkEdit.canMakeTransfer(checking, oneLegged))

        // Split parents are kept out until their child rows can be linked as a unit.
        var splitParent = checking
        splitParent.isParent = true
        #expect(!TransactionBulkEdit.canMakeTransfer(splitParent, card))

        var splitChild = card
        splitChild.parentId = "tx-parent"
        #expect(!TransactionBulkEdit.canMakeTransfer(checking, splitChild))
    }

    @Test func linksExistingRowsWithoutCreatingTransactionsOrChangingTheirDetails() async throws {
        let (store, database, path) = try await makeFixture()
        defer { cleanup(path) }
        let checking = transaction(
            id: "tx-checking", accountId: "acct-checking", date: 20_261_210,
            amount: -6703, categoryId: "cat-bills", notes: "Card payment",
            cleared: true, reconciled: false
        )
        let card = transaction(
            id: "tx-card", accountId: "acct-card", date: 20_261_211,
            amount: 6703, categoryId: "cat-bills", notes: "Payment received",
            cleared: false, reconciled: false
        )
        try database.insertTransaction(checking)
        try database.insertTransaction(card)

        let succeeded = await store.makeTransfer(checking, card)
        #expect(succeeded)

        let all = try rows(path: path)
        #expect(all.count == 2)
        let source = try #require(all.first { $0["id"] as String == checking.id })
        let target = try #require(all.first { $0["id"] as String == card.id })

        #expect(source["transferred_id"] == card.id)
        #expect(target["transferred_id"] == checking.id)
        #expect(source["description"] == "payee-card")
        #expect(target["description"] == "payee-checking")
        #expect(source["category"] == nil)
        #expect(target["category"] == nil)

        #expect(source["date"] == 20_261_210)
        #expect(target["date"] == 20_261_211)
        #expect(source["amount"] == -6703)
        #expect(target["amount"] == 6703)
        #expect(source["cleared"] == 1)
        #expect(target["cleared"] == 0)
        #expect(source["reconciled"] == 0)
        #expect(target["reconciled"] == 0)
        #expect(source["notes"] == "Card payment")
        #expect(target["notes"] == "Payment received")
        #expect(source["imported_description"] == "RAW tx-checking")
        #expect(target["imported_description"] == "RAW tx-card")
    }

    @Test func linksImportedRowsThatAlreadyCarryATransferPayee() async throws {
        let (store, database, path) = try await makeFixture()
        defer { cleanup(path) }
        var checking = transaction(
            id: "tx-checking", accountId: "acct-checking", date: 20_261_210,
            amount: -6703, categoryId: nil, notes: "Payment", cleared: true, reconciled: false
        )
        checking.payeeId = "payee-card"
        var card = transaction(
            id: "tx-card", accountId: "acct-card", date: 20_261_211,
            amount: 6703, categoryId: nil, notes: "Payment", cleared: true, reconciled: false
        )
        // Points at the wrong account, so linking has to correct it.
        card.payeeId = "payee-brokerage"
        try database.insertTransaction(checking)
        try database.insertTransaction(card)

        #expect(await store.makeTransfer(checking, card))

        let all = try rows(path: path)
        #expect(all.count == 2)
        let source = try #require(all.first { $0["id"] as String == checking.id })
        let target = try #require(all.first { $0["id"] as String == card.id })
        #expect(source["transferred_id"] == card.id)
        #expect(target["transferred_id"] == checking.id)
        #expect(source["description"] == "payee-card")
        #expect(target["description"] == "payee-checking")
    }

    @Test func requiresConfirmationBeforeLinkingReconciledTransactions() async throws {
        let (store, database, path) = try await makeFixture()
        defer { cleanup(path) }
        let checking = transaction(
            id: "tx-checking", accountId: "acct-checking", date: 20_261_210,
            amount: -6703, categoryId: "cat-bills", notes: "Payment",
            cleared: true, reconciled: true
        )
        let card = transaction(
            id: "tx-card", accountId: "acct-card", date: 20_261_211,
            amount: 6703, categoryId: "cat-bills", notes: "Payment",
            cleared: false, reconciled: false
        )
        try database.insertTransaction(checking)
        try database.insertTransaction(card)

        let rejected = await store.makeTransfer(checking, card)
        #expect(!rejected)
        #expect(store.error == BudgetStoreError.reconciledTransferNeedsConfirmation.localizedDescription)

        let unchanged = try rows(path: path)
        #expect(unchanged.count == 2)
        #expect(unchanged.allSatisfy { $0["transferred_id"] == nil })
        #expect(unchanged.allSatisfy { $0["description"] as String == "payee-bank" })

        let confirmed = await store.makeTransfer(checking, card, confirmedReconciled: true)
        #expect(confirmed)

        let linked = try rows(path: path)
        let source = try #require(linked.first { $0["id"] as String == checking.id })
        let target = try #require(linked.first { $0["id"] as String == card.id })
        #expect(source["transferred_id"] == card.id)
        #expect(target["transferred_id"] == checking.id)
        #expect(source["reconciled"] == 1)
        #expect(target["reconciled"] == 0)
    }

    @Test func preservesBothCategoriesForMixedBudgetTransfer() async throws {
        let (store, database, path) = try await makeFixture()
        defer { cleanup(path) }
        let checking = transaction(
            id: "tx-checking", accountId: "acct-checking", date: 20_261_210,
            amount: -4500, categoryId: "cat-checking", notes: "Investment",
            cleared: true, reconciled: false
        )
        let brokerage = transaction(
            id: "tx-brokerage", accountId: "acct-brokerage", date: 20_261_211,
            amount: 4500, categoryId: "cat-brokerage", notes: "Investment",
            cleared: false, reconciled: false
        )
        try database.insertTransaction(checking)
        try database.insertTransaction(brokerage)

        let succeeded = await store.makeTransfer(checking, brokerage)
        #expect(succeeded)

        let all = try rows(path: path)
        let budgetedLeg = try #require(all.first { $0["id"] as String == checking.id })
        let offBudgetLeg = try #require(all.first { $0["id"] as String == brokerage.id })
        #expect(budgetedLeg["category"] == "cat-checking")
        #expect(offBudgetLeg["category"] == "cat-brokerage")
        #expect(all.count == 2)
    }

    @Test func rejectsMismatchedTransactionsWithoutChangingEitherRow() async throws {
        let (store, database, path) = try await makeFixture()
        defer { cleanup(path) }
        let checking = transaction(
            id: "tx-checking", accountId: "acct-checking", date: 20_261_210,
            amount: -6703, categoryId: "cat-bills", notes: "Payment",
            cleared: true, reconciled: false
        )
        let card = transaction(
            id: "tx-card", accountId: "acct-card", date: 20_261_211,
            amount: 6704, categoryId: "cat-bills", notes: "Payment",
            cleared: false, reconciled: false
        )
        try database.insertTransaction(checking)
        try database.insertTransaction(card)

        let succeeded = await store.makeTransfer(checking, card)
        #expect(!succeeded)
        #expect(store.error == BudgetStoreError.invalidTransferSelection.localizedDescription)

        let all = try rows(path: path)
        #expect(all.count == 2)
        #expect(all.allSatisfy { $0["transferred_id"] == nil })
        let unchangedChecking = try #require(all.first { $0["id"] as String == checking.id })
        let unchangedCard = try #require(all.first { $0["id"] as String == card.id })
        #expect(unchangedChecking["description"] == "payee-bank")
        #expect(unchangedCard["description"] == "payee-bank")
    }
}
