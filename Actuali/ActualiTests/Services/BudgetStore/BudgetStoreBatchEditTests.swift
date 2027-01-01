import Foundation
import GRDB
import Testing
@testable import Actuali

@MainActor
struct BudgetStoreBatchEditTests {
    private func makeStore() async throws -> (BudgetStore, BudgetDatabase, URL) {
        let (database, tempURL) = try await makeTestDatabase(TestSchema.core + ["""
        INSERT INTO accounts (id, name, offbudget, closed, sort_order, tombstone) VALUES
            ('acct-1', 'Checking', 0, 0, 1, 0),
            ('acct-2', 'Savings', 0, 0, 2, 0),
            ('acct-3', 'Off Budget', 1, 0, 3, 0);
        INSERT INTO payees (id, name, transfer_acct, tombstone) VALUES
            ('payee-transfer-1', 'Transfer: Checking', 'acct-1', 0),
            ('payee-transfer-2', 'Transfer: Savings', 'acct-2', 0),
            ('payee-transfer-3', 'Transfer: Off Budget', 'acct-3', 0);
        INSERT INTO payee_mapping (id, targetId) VALUES
            ('payee-transfer-1', 'payee-transfer-1'),
            ('payee-transfer-2', 'payee-transfer-2'),
            ('payee-transfer-3', 'payee-transfer-3');
        """])
        let store = BudgetStore.previewInstance()
        let syncClient = try await makeTestSyncClient(database: database)
        store.configureForTesting(database: database, syncClient: syncClient)
        store.accounts = try await database.fetchAccounts()
        store.payees = try await database.fetchPayees()
        return (store, database, tempURL)
    }

    private func transaction(
        _ id: String, amount: Int = -1000, notes: String? = nil,
        categoryId: String? = nil, reconciled: Bool = false
    ) -> Transaction {
        Transaction(
            id: id, accountId: "acct-1", date: 20_260_810, amount: amount,
            payeeId: nil, payeeName: nil, categoryId: categoryId, categoryName: nil,
            notes: notes, cleared: false, reconciled: reconciled, transferId: nil,
            isParent: false, parentId: nil, tombstone: false, sortOrder: 100
        )
    }

    private func stored(_ database: BudgetDatabase, _ id: String) async throws -> Transaction? {
        try await database.fetchTransactions(limit: 1000).first { $0.id == id }
    }

    @Test
    func totalIsTheNetAmountOfTheSelection() {
        let selection = [transaction("a", amount: -2500), transaction("b", amount: 1000), transaction("c", amount: -300)]
        #expect(TransactionBulkEdit.total(of: selection) == -1800)
        #expect(TransactionBulkEdit.total(of: []) == 0)
    }

    @Test
    func addingATagAppendsItToTheNote() {
        #expect(TransactionBulkEdit.notes(adding: "trip", to: nil) == "#trip")
        #expect(TransactionBulkEdit.notes(adding: "#trip", to: "  ") == "#trip")
        #expect(TransactionBulkEdit.notes(adding: "trip", to: "Hotel #food") == "Hotel #food #trip")
    }

    @Test
    func addingATagSkipsNotesThatAlreadyHaveIt() {
        #expect(TransactionBulkEdit.notes(adding: "trip", to: "Hotel #Trip") == nil)
        #expect(TransactionBulkEdit.notes(adding: "trip", to: "#trip") == nil)
        // A longer tag that merely starts with the same letters is a different tag.
        #expect(TransactionBulkEdit.notes(adding: "trip", to: "#trips") == "#trips #trip")
        #expect(TransactionBulkEdit.notes(adding: "two words", to: "x") == nil)
    }

    @Test
    func scheduleActionUnlinksOnlyWhenEverySelectedRowIsLinked() {
        var linked = transaction("a")
        linked.schedule = "sched-1"
        let plain = transaction("b")
        #expect(TransactionBulkEdit.allLinkedToSchedule([linked]))
        #expect(!TransactionBulkEdit.allLinkedToSchedule([linked, plain]))
        #expect(!TransactionBulkEdit.allLinkedToSchedule([]))
    }

    @Test
    func linkTransactionsSetsAndClearsTheScheduleAndSyncsIt() async throws {
        let (store, database, tempURL) = try await makeStore()
        defer { try? FileManager.default.removeItem(at: tempURL) }
        let a = transaction("tx-a"), b = transaction("tx-b")
        try await store.createTransaction(a)
        try await store.createTransaction(b)

        try await store.linkTransactions([a, b], to: "sched-1")

        #expect(try await stored(database, "tx-a")?.schedule == "sched-1")
        #expect(try await stored(database, "tx-b")?.schedule == "sched-1")
        for row in ["tx-a", "tx-b"] {
            let values = try await database.dbQueueForTesting.read { db in
                try String.fetchAll(db, sql: """
                SELECT value FROM messages_crdt WHERE row = ? AND column = 'schedule' ORDER BY id
                """, arguments: [row])
            }
            #expect(values.last == "S:sched-1")
        }

        let linked = try #require(try await stored(database, "tx-a"))
        try await store.linkTransactions([linked], to: nil)
        #expect(try await stored(database, "tx-a")?.schedule == nil)
        #expect(try await stored(database, "tx-b")?.schedule == "sched-1")
        let cleared = try await database.dbQueueForTesting.read { db in
            try String.fetchAll(db, sql: """
            SELECT value FROM messages_crdt WHERE row = 'tx-a' AND column = 'schedule' ORDER BY id
            """)
        }
        #expect(cleared.last == "0:", "unlink syncs a null, not only a local clear")
    }

    @Test
    func linkTransactionsLeavesReconciledRowsAlone() async throws {
        let (store, database, tempURL) = try await makeStore()
        defer { try? FileManager.default.removeItem(at: tempURL) }
        let open = transaction("tx-open")
        let locked = transaction("tx-locked", reconciled: true)
        try await store.createTransaction(open)
        try await store.createTransaction(locked)

        try await store.linkTransactions([open, locked], to: "sched-1")

        #expect(try await stored(database, "tx-open")?.schedule == "sched-1")
        #expect(try await stored(database, "tx-locked")?.schedule == nil)
        #expect(store.error?.isEmpty == false, "the locked row is reported")
    }

    @Test
    func settingClearedStatusForASplitChildUpdatesItsParentAndSiblings() async throws {
        let (store, database, tempURL) = try await makeStore()
        defer { try? FileManager.default.removeItem(at: tempURL) }
        try await store.saveTransaction(BudgetStore.TransactionForm(
            accountId: "acct-1",
            type: .expense,
            amount: "10.00",
            payeeName: "",
            transferToAccountId: nil,
            categoryId: nil,
            notes: "",
            date: Date(),
            cleared: false,
            splits: [
                .init(amount: "6.00"),
                .init(amount: "4.00"),
            ]
        ), newId: "split-parent")

        let parent = try #require(try await database.fetchTransaction(id: "split-parent"))
        let children = try await database.fetchChildTransactions(parentId: parent.id)
        #expect(children.count == 2)

        let reconciledChild = children[0]
        let editableChild = children[1]
        try await database.dbQueueForTesting.write { db in
            try db.execute(
                sql: "UPDATE transactions SET reconciled = 1 WHERE id = ?",
                arguments: [reconciledChild.id]
            )
        }

        await store.setClearedStatus(transactions: [editableChild], cleared: true)

        #expect(try await database.fetchTransaction(id: parent.id)?.cleared == true)
        let afterFirstUpdate = try await database.fetchChildTransactions(parentId: parent.id)
        #expect(afterFirstUpdate.first(where: { $0.id == reconciledChild.id })?.reconciled == true)
        #expect(afterFirstUpdate.first(where: { $0.id == reconciledChild.id })?.cleared == false)
        #expect(afterFirstUpdate.first(where: { $0.id == editableChild.id })?.cleared == true)

        // Even when the parent already has the requested state, selecting an
        // editable child repairs a sibling that is out of sync.
        try await database.dbQueueForTesting.write { db in
            try db.execute(
                sql: "UPDATE transactions SET cleared = 0 WHERE id = ?",
                arguments: [editableChild.id]
            )
        }
        let selectedChild = try #require(
            try await database.fetchChildTransactions(parentId: parent.id)
                .first(where: { $0.id == editableChild.id })
        )
        await store.setClearedStatus(transactions: [selectedChild], cleared: true)
        #expect(try await database.fetchTransaction(id: parent.id)?.cleared == true)
        let afterRepair = try await database.fetchChildTransactions(parentId: parent.id)
        #expect(afterRepair.first(where: { $0.id == reconciledChild.id })?.cleared == false)
        #expect(afterRepair.first(where: { $0.id == editableChild.id })?.cleared == true)
    }

    @Test
    func settingClearedStatusForChildrenOfAReconciledParentCountsTheParentOnce() async throws {
        let (store, database, tempURL) = try await makeStore()
        defer { try? FileManager.default.removeItem(at: tempURL) }
        try await store.saveTransaction(BudgetStore.TransactionForm(
            accountId: "acct-1",
            type: .expense,
            amount: "10.00",
            payeeName: "",
            transferToAccountId: nil,
            categoryId: nil,
            notes: "",
            date: Date(),
            cleared: false,
            splits: [
                .init(amount: "6.00"),
                .init(amount: "4.00"),
            ]
        ), newId: "locked-split-parent")

        let parent = try #require(try await database.fetchTransaction(id: "locked-split-parent"))
        try await database.dbQueueForTesting.write { db in
            try db.execute(
                sql: "UPDATE transactions SET reconciled = 1 WHERE id = ?",
                arguments: [parent.id]
            )
        }
        let children = try await database.fetchChildTransactions(parentId: parent.id)
        #expect(children.count == 2)
        #expect(children.allSatisfy { !$0.reconciled })

        await store.setClearedStatus(transactions: children, cleared: true)

        #expect(store.error == BudgetStore.lockedReconciledMessage(count: 1))
        #expect(try await database.fetchTransaction(id: parent.id)?.cleared == false)
        let unchangedChildren = try await database.fetchChildTransactions(parentId: parent.id)
        #expect(unchangedChildren.allSatisfy { !$0.cleared })
    }

    /// The Uncategorized list shows split children, so the bulk bar can hold
    /// one without its parent.
    @Test
    func deletingAndDuplicatingLeaveSplitChildrenAlone() async throws {
        let (store, database, tempURL) = try await makeStore()
        defer { try? FileManager.default.removeItem(at: tempURL) }
        try await store.saveTransaction(BudgetStore.TransactionForm(
            accountId: "acct-1",
            type: .expense,
            amount: "10.00",
            payeeName: "",
            transferToAccountId: nil,
            categoryId: nil,
            notes: "",
            date: Date(),
            cleared: false,
            splits: [
                .init(amount: "6.00"),
                .init(amount: "4.00"),
            ]
        ), newId: "kept-split-parent")
        let child = try #require(
            try await database.fetchChildTransactions(parentId: "kept-split-parent").first
        )

        await store.duplicateTransactions([child])
        #expect(try await database.fetchTransactions(limit: 1000).count == 1)
        #expect(store.error == BudgetStore.skippedTransfersAndSplitsMessage(count: 1))

        store.error = nil
        await store.deleteTransactions([child])
        let children = try await database.fetchChildTransactions(parentId: "kept-split-parent")
        #expect(children.map(\.amount).reduce(0, +) == -1000, "the split still adds up")
        #expect(store.error == BudgetStore.skippedTransfersAndSplitsMessage(count: 1))
    }

    @Test
    func setCategoryAppliesToEverySelectedTransaction() async throws {
        let (store, database, tempURL) = try await makeStore()
        defer { try? FileManager.default.removeItem(at: tempURL) }
        let a = transaction("tx-a"), b = transaction("tx-b", categoryId: "cat-old")
        try await store.createTransaction(a)
        try await store.createTransaction(b)

        await store.setCategory("cat-new", for: [a, b])

        #expect(try await stored(database, "tx-a")?.categoryId == "cat-new")
        #expect(try await stored(database, "tx-b")?.categoryId == "cat-new")
        #expect(store.error == nil)
    }

    @Test
    func setCategoryLeavesReconciledAndTransferRowsAlone() async throws {
        let (store, database, tempURL) = try await makeStore()
        defer { try? FileManager.default.removeItem(at: tempURL) }
        let open = transaction("tx-open")
        let locked = transaction("tx-locked", reconciled: true)
        try await store.createTransaction(open)
        try await store.createTransaction(locked)
        try await store.createTransfer(
            fromAccountId: "acct-1", toAccountId: "acct-2", amountCents: 5000,
            date: 20_260_810, notes: nil, cleared: false
        )
        let transferLeg = try await database.fetchTransactions(limit: 1000).first { $0.transferId != nil }
        let leg = try #require(transferLeg)

        await store.setCategory("cat-new", for: [open, locked, leg])

        #expect(try await stored(database, "tx-open")?.categoryId == "cat-new")
        #expect(try await stored(database, "tx-locked")?.categoryId == nil)
        #expect(try await stored(database, leg.id)?.categoryId == nil)
        #expect(store.error?.isEmpty == false, "the skipped rows are reported")
    }

    @Test
    func setCategoryAllowsTransferLegsThatNeedAnOffBudgetCategory() async throws {
        let (store, database, tempURL) = try await makeStore()
        defer { try? FileManager.default.removeItem(at: tempURL) }
        try await store.createTransfer(
            fromAccountId: "acct-1", toAccountId: "acct-3", amountCents: 5000,
            date: 20_260_810, notes: nil, cleared: false
        )
        let transferLeg = try #require(
            try await database.fetchTransactions(limit: 1000).first {
                $0.accountId == "acct-1" && $0.transferId != nil
            }
        )
        #expect(transferLeg.needsCategory(offBudgetAccountIds: store.offBudgetAccountIds))

        await store.setCategory("cat-new", for: [transferLeg])

        #expect(try await stored(database, transferLeg.id)?.categoryId == "cat-new")
        #expect(store.error == nil)

        let categorizedLeg = try #require(try await stored(database, transferLeg.id))
        await store.setCategory(nil, for: [categorizedLeg])
        #expect(try await stored(database, transferLeg.id)?.categoryId == nil)
        #expect(store.error == nil)
    }

    @Test
    func addTagWritesItIntoEachNoteOnce() async throws {
        let (store, database, tempURL) = try await makeStore()
        defer { try? FileManager.default.removeItem(at: tempURL) }
        let plain = transaction("tx-plain")
        let noted = transaction("tx-noted", notes: "Hotel #food")
        let already = transaction("tx-already", notes: "Flight #trip")
        for tx in [plain, noted, already] {
            try await store.createTransaction(tx)
        }

        await store.addTag("trip", to: [plain, noted, already])

        #expect(try await stored(database, "tx-plain")?.notes == "#trip")
        #expect(try await stored(database, "tx-noted")?.notes == "Hotel #food #trip")
        #expect(try await stored(database, "tx-already")?.notes == "Flight #trip")
    }

    @Test
    func addTagRejectsInvalidNamesAndLeavesReconciledRowsAlone() async throws {
        let (store, database, tempURL) = try await makeStore()
        defer { try? FileManager.default.removeItem(at: tempURL) }
        let open = transaction("tx-open")
        let locked = transaction("tx-locked", reconciled: true)
        try await store.createTransaction(open)
        try await store.createTransaction(locked)

        await store.addTag("two words", to: [open])
        #expect(try await stored(database, "tx-open")?.notes == nil)

        await store.addTag("trip", to: [open, locked])
        #expect(try await stored(database, "tx-open")?.notes == "#trip")
        #expect(try await stored(database, "tx-locked")?.notes == nil)
        #expect(store.error?.isEmpty == false, "the locked row is reported")
    }

    // MARK: - Merge

    private func mergeable(
        _ id: String, date: Int = 20_260_810, payeeId: String? = nil, notes: String? = nil,
        categoryId: String? = nil, cleared: Bool = false, imported: String? = nil, financialId: String? = nil
    ) -> Transaction {
        var tx = Transaction(
            id: id, accountId: "acct-1", date: date, amount: -4200,
            payeeId: payeeId, payeeName: nil, categoryId: categoryId, categoryName: nil,
            notes: notes, cleared: cleared, reconciled: false, transferId: nil,
            isParent: false, parentId: nil, tombstone: false, sortOrder: 100
        )
        tx.importedPayee = imported
        tx.financialId = financialId
        return tx
    }

    @Test
    func mergeRequiresSameAccountAndAmountAndCompatibleTransferDestinations() {
        let a = mergeable("a")
        var otherAccount = mergeable("b")
        otherAccount.accountId = "acct-2"
        var otherAmount = mergeable("c")
        otherAmount.amount = -100

        var transfer = mergeable("d")
        transfer.transferId = "other-leg"
        transfer.transferAcct = "acct-2"
        transfer.payeeId = "payee-transfer-2"

        var sameDestination = mergeable("e")
        sameDestination.transferId = "other-leg-2"
        sameDestination.transferAcct = "acct-2"
        sameDestination.payeeId = "payee-transfer-2"

        var differentDestination = mergeable("f")
        differentDestination.transferId = "other-leg-3"
        differentDestination.transferAcct = "acct-3"
        differentDestination.payeeId = "payee-transfer-3"

        var incompleteTransfer = mergeable("g")
        incompleteTransfer.transferAcct = "acct-2"
        incompleteTransfer.payeeId = "payee-transfer-2"

        #expect(TransactionBulkEdit.canMerge(a, mergeable("b")))
        #expect(!TransactionBulkEdit.canMerge(a, a))
        #expect(!TransactionBulkEdit.canMerge(a, otherAccount))
        #expect(!TransactionBulkEdit.canMerge(a, otherAmount))
        #expect(TransactionBulkEdit.canMerge(a, transfer))
        #expect(TransactionBulkEdit.canMerge(transfer, sameDestination))
        #expect(!TransactionBulkEdit.canMerge(transfer, differentDestination))
        #expect(!TransactionBulkEdit.canMerge(transfer, incompleteTransfer))
    }

    @Test
    func mergeKeepsTheImportedThenTheOneWithAnImportedPayeeThenTheEarlier() {
        let early = mergeable("early", date: 20_260_801)
        let late = mergeable("late", date: 20_260_809)
        #expect(TransactionBulkEdit.keepAndDrop(early, late, importedIds: []).keep.id == "early")
        #expect(TransactionBulkEdit.keepAndDrop(late, early, importedIds: []).keep.id == "early")
        #expect(TransactionBulkEdit.keepAndDrop(early, late, importedIds: ["late"]).keep.id == "late")
        let withPayee = mergeable("late", date: 20_260_809, imported: "COFFEE #12")
        #expect(TransactionBulkEdit.keepAndDrop(early, withPayee, importedIds: []).keep.id == "late")
    }

    @Test
    func mergeFillsBlanksFromTheDroppedTransaction() {
        let keep = mergeable("keep", payeeId: nil, notes: "", categoryId: nil, cleared: false)
        let drop = mergeable("drop", payeeId: "p-1", notes: "Lunch #food", categoryId: "cat-1", cleared: true)
        let merged = TransactionBulkEdit.merged(keep: keep, drop: drop)
        #expect(merged.payeeId == "p-1")
        #expect(merged.notes == "Lunch #food")
        #expect(merged.categoryId == "cat-1")
        #expect(merged.cleared)

        let full = mergeable("full", payeeId: "p-2", notes: "Mine", categoryId: "cat-2")
        let kept = TransactionBulkEdit.merged(keep: full, drop: drop)
        #expect(kept.payeeId == "p-2")
        #expect(kept.notes == "Mine")
        #expect(kept.categoryId == "cat-2")
    }

    @Test
    func mergeKeepsOneTransactionWithTheCombinedFieldsAndDeletesTheOther() async throws {
        let (store, database, tempURL) = try await makeStore()
        defer { try? FileManager.default.removeItem(at: tempURL) }
        let imported = mergeable("imported", date: 20_260_809, financialId: "bank-1")
        let manual = mergeable("manual", date: 20_260_801, notes: "Dinner #out", categoryId: "cat-food", cleared: true)
        try await store.createTransaction(imported)
        try await store.createTransaction(manual)

        await store.mergeTransactions(manual, imported)

        let all = try await database.fetchTransactions(limit: 1000)
        #expect(all.map(\.id) == ["imported"], "the imported row survives and the manual one is gone")
        let kept = try #require(all.first)
        #expect(kept.notes == "Dinner #out")
        #expect(kept.categoryId == "cat-food")
        #expect(kept.cleared)
        #expect(store.error == nil)
    }

    @Test
    func mergeTransferWithAnImportedNormalTransactionKeepsTheTransferPair() async throws {
        let (store, database, tempURL) = try await makeStore()
        defer { try? FileManager.default.removeItem(at: tempURL) }
        try await store.createTransfer(
            fromAccountId: "acct-1", toAccountId: "acct-2", amountCents: 4200,
            date: 20_260_810, notes: "Transfer memo", cleared: false,
            sourceId: "transfer-source"
        )
        let transfer = try #require(try await stored(database, "transfer-source"))
        let partnerId = try #require(transfer.transferId)
        let partner = try #require(try await database.fetchTransaction(id: partnerId))
        let imported = mergeable("bank-imported", notes: "Bank memo", categoryId: "cat-test", financialId: "bank-1")
        try await store.createTransaction(imported)

        await store.mergeTransactions(transfer, imported)

        let kept = try #require(try await stored(database, imported.id))
        let keptPartner = try #require(try await stored(database, partner.id))
        #expect(kept.transferId == partner.id)
        #expect(kept.payeeId == transfer.payeeId, "the transfer payee replaces the ordinary payee")
        #expect(keptPartner.transferId == kept.id)
        #expect(kept.notes == "Bank memo")
        #expect(kept.categoryId == nil, "a transfer between on-budget accounts carries no category")
        #expect(try await stored(database, transfer.id) == nil)
        #expect(store.error == nil)
    }

    @Test
    func mergeKeepsTheTransferWhenTheOrdinaryTransactionIsLater() async throws {
        let (store, database, tempURL) = try await makeStore()
        defer { try? FileManager.default.removeItem(at: tempURL) }
        try await store.createTransfer(
            fromAccountId: "acct-1", toAccountId: "acct-2", amountCents: 4200,
            date: 20_260_801, notes: "Transfer memo", cleared: false,
            sourceId: "transfer-source"
        )
        let transfer = try #require(try await stored(database, "transfer-source"))
        let partnerId = try #require(transfer.transferId)
        let partner = try #require(try await database.fetchTransaction(id: partnerId))
        let ordinary = mergeable("ordinary", date: 20_260_812)
        try await store.createTransaction(ordinary)

        #expect(await store.mergeTransactions(ordinary, transfer))

        let kept = try #require(try await stored(database, transfer.id))
        let keptPartner = try #require(try await stored(database, partner.id))
        #expect(kept.transferId == partner.id)
        #expect(keptPartner.transferId == transfer.id)
        #expect(try await stored(database, ordinary.id) == nil)
        #expect(store.error == nil)
    }

    @Test
    func mergeRejectsTransfersWithSplitChildPartners() async throws {
        let (store, database, tempURL) = try await makeStore()
        defer { try? FileManager.default.removeItem(at: tempURL) }
        try await store.createTransfer(
            fromAccountId: "acct-1", toAccountId: "acct-2", amountCents: 4200,
            date: 20_260_801, notes: nil, cleared: false, sourceId: "source-a"
        )
        try await store.createTransfer(
            fromAccountId: "acct-1", toAccountId: "acct-2", amountCents: 4200,
            date: 20_260_803, notes: nil, cleared: false, sourceId: "source-b"
        )
        let sourceA = try #require(try await stored(database, "source-a"))
        let sourceB = try #require(try await stored(database, "source-b"))
        let partnerAId = try #require(sourceA.transferId)
        let partnerBId = try #require(sourceB.transferId)

        var parentA = mergeable("parent-a")
        parentA.accountId = "acct-2"
        parentA.amount = 4200
        parentA.isParent = true
        var parentB = mergeable("parent-b")
        parentB.accountId = "acct-2"
        parentB.amount = 4200
        parentB.isParent = true
        try await store.createTransaction(parentA)
        try await store.createTransaction(parentB)
        let parentAId = parentA.id
        let parentBId = parentB.id
        try await database.dbQueueForTesting.write { db in
            try db.execute(
                sql: "UPDATE transactions SET isChild = 1, parent_id = ? WHERE id = ?",
                arguments: [parentAId, partnerAId]
            )
            try db.execute(
                sql: "UPDATE transactions SET isChild = 1, parent_id = ? WHERE id = ?",
                arguments: [parentBId, partnerBId]
            )
        }

        let mergeSucceeded = await store.mergeTransactions(sourceA, sourceB)
        #expect(!mergeSucceeded)
        #expect(try await stored(database, sourceA.id)?.transferId == partnerAId)
        #expect(try await stored(database, sourceB.id)?.transferId == partnerBId)
        #expect(try await database.fetchSplitChild(id: partnerAId)?.transferId == sourceA.id)
        #expect(try await database.fetchSplitChild(id: partnerBId)?.transferId == sourceB.id)
        #expect(store.error == BudgetStoreError.transferPartnerIsSplitChild.localizedDescription)
    }

    @Test
    func mergeTransferBatchRollsBackEveryLegWhenMessagePersistenceFails() async throws {
        let (store, database, tempURL) = try await makeStore()
        defer { try? FileManager.default.removeItem(at: tempURL) }
        try await store.createTransfer(
            fromAccountId: "acct-1", toAccountId: "acct-2", amountCents: 4200,
            date: 20_260_801, notes: "First transfer", cleared: false, sourceId: "source-a"
        )
        try await store.createTransfer(
            fromAccountId: "acct-1", toAccountId: "acct-2", amountCents: 4200,
            date: 20_260_803, notes: "Second transfer", cleared: true, sourceId: "source-b"
        )
        let sourceA = try #require(try await stored(database, "source-a"))
        let sourceB = try #require(try await stored(database, "source-b"))
        let partnerAId = try #require(sourceA.transferId)
        let partnerBId = try #require(sourceB.transferId)
        try await database.dbQueueForTesting.write { db in
            try db.execute(sql: """
            CREATE TRIGGER reject_transfer_merge_message BEFORE INSERT ON messages_crdt
            BEGIN SELECT RAISE(ABORT, 'test failure'); END;
            """)
        }

        let mergeSucceeded = await store.mergeTransactions(sourceA, sourceB)
        #expect(!mergeSucceeded)
        #expect(try await stored(database, sourceA.id)?.transferId == partnerAId)
        #expect(try await stored(database, sourceB.id)?.transferId == partnerBId)
        #expect(try await stored(database, partnerAId)?.transferId == sourceA.id)
        #expect(try await stored(database, partnerBId)?.transferId == sourceB.id)
        #expect(store.error?.isEmpty == false)
    }

    @Test
    func mergeTwoTransfersKeepsCategoriesOnlyOnTheOnBudgetLeg() async throws {
        let (store, database, tempURL) = try await makeStore()
        defer { try? FileManager.default.removeItem(at: tempURL) }
        try await database.dbQueueForTesting.write { db in
            try db.execute(sql: "UPDATE accounts SET offbudget = 1 WHERE id = 'acct-1'")
        }
        store.accounts = try await database.fetchAccounts()
        try await store.createTransfer(
            fromAccountId: "acct-1", toAccountId: "acct-2", amountCents: 4200,
            date: 20_260_801, notes: nil, cleared: false, categoryId: "cat-test",
            sourceId: "source-a"
        )
        try await store.createTransfer(
            fromAccountId: "acct-1", toAccountId: "acct-2", amountCents: 4200,
            date: 20_260_803, notes: nil, cleared: false, categoryId: "cat-test",
            sourceId: "source-b"
        )
        let sourceA = try #require(try await stored(database, "source-a"))
        let sourceB = try #require(try await stored(database, "source-b"))
        let partnerAId = try #require(sourceA.transferId)

        #expect(sourceA.categoryId == nil)
        #expect(try await stored(database, partnerAId)?.categoryId == "cat-test")
        #expect(await store.mergeTransactions(sourceA, sourceB))

        let keptSource = try #require(try await stored(database, sourceA.id))
        let keptPartner = try #require(try await stored(database, partnerAId))
        #expect(keptSource.categoryId == nil)
        #expect(keptPartner.categoryId == "cat-test")
    }

    @Test
    func mergeTwoTransfersChoosesTheSurvivingPartnerIndependently() async throws {
        let (store, database, tempURL) = try await makeStore()
        defer { try? FileManager.default.removeItem(at: tempURL) }
        try await store.createTransfer(
            fromAccountId: "acct-1", toAccountId: "acct-2", amountCents: 4200,
            date: 20_260_801, notes: "First transfer", cleared: false,
            sourceId: "source-a"
        )
        try await store.createTransfer(
            fromAccountId: "acct-1", toAccountId: "acct-2", amountCents: 4200,
            date: 20_260_803, notes: "Second transfer", cleared: true,
            sourceId: "source-b"
        )

        let sourceA = try #require(try await stored(database, "source-a"))
        let sourceB = try #require(try await stored(database, "source-b"))
        let partnerAId = try #require(sourceA.transferId)
        let partnerBId = try #require(sourceB.transferId)
        let partnerA = try #require(try await database.fetchTransaction(id: partnerAId))
        let partnerB = try #require(try await database.fetchTransaction(id: partnerBId))

        #expect(TransactionBulkEdit.canMerge(sourceA, sourceB))

        // Source A wins on its earlier date; partner B wins independently.
        var laterPartnerA = partnerA
        laterPartnerA.date = 20_260_820
        try database.updateTransaction(laterPartnerA)
        var earlierPartnerB = partnerB
        earlierPartnerB.date = 20_260_802
        try database.updateTransaction(earlierPartnerB)

        await store.mergeTransactions(sourceA, sourceB)

        let keptSource = try #require(try await stored(database, sourceA.id))
        let keptPartner = try #require(try await stored(database, partnerB.id))
        #expect(keptSource.transferId == partnerB.id)
        #expect(keptPartner.transferId == sourceA.id)
        #expect(try await stored(database, sourceB.id) == nil)
        #expect(try await stored(database, partnerA.id) == nil)
        #expect(store.error == nil)
    }

    @Test
    func mergeRefusesATransferWhosePartnerNoLongerPointsBack() async throws {
        let (store, database, tempURL) = try await makeStore()
        defer { try? FileManager.default.removeItem(at: tempURL) }
        try await store.createTransfer(
            fromAccountId: "acct-1", toAccountId: "acct-2", amountCents: 4200,
            date: 20_260_810, notes: nil, cleared: false,
            sourceId: "transfer-source"
        )
        let transfer = try #require(try await stored(database, "transfer-source"))
        let partnerId = try #require(transfer.transferId)
        var partner = try #require(try await database.fetchTransaction(id: partnerId))
        partner.transferId = nil
        try database.updateTransaction(partner)

        let normal = mergeable("normal")
        try await store.createTransaction(normal)

        await store.mergeTransactions(transfer, normal)

        #expect(try await stored(database, transfer.id)?.transferId == partnerId)
        #expect(try await stored(database, partner.id)?.transferId == nil)
        #expect(try await stored(database, normal.id) != nil)
        #expect(store.error?.isEmpty == false)
    }

    @Test
    func mergeMovesTheSplitOfTheDroppedTransactionToTheKeptOne() async throws {
        let (store, database, tempURL) = try await makeStore()
        defer { try? FileManager.default.removeItem(at: tempURL) }
        let keep = mergeable("keep", date: 20_260_801)
        var parent = mergeable("parent", date: 20_260_809)
        parent.isParent = true
        var childA = mergeable("child-a", categoryId: "cat-a")
        childA.amount = -2000
        childA.parentId = "parent"
        var childB = mergeable("child-b", categoryId: "cat-b")
        childB.amount = -2200
        childB.parentId = "parent"
        try await store.createTransaction(keep)
        try await store.createTransaction(parent)
        try await store.createTransaction(childA)
        try await store.createTransaction(childB)

        await store.mergeTransactions(keep, parent)

        let kept = try #require(try await stored(database, "keep"))
        #expect(kept.isParent)
        #expect(kept.categoryId == nil)
        let children = try await database.fetchChildTransactions(parentId: "keep")
        #expect(Set(children.map(\.id)) == ["child-a", "child-b"])
        #expect(try await stored(database, "parent") == nil)
    }

    @Test
    func mergePersistsCarriedScheduleLocallyAndInTheSyncLog() async throws {
        let (store, database, tempURL) = try await makeStore()
        defer { try? FileManager.default.removeItem(at: tempURL) }
        let keep = mergeable("keep", date: 20_260_801)
        var drop = mergeable("drop", date: 20_260_809)
        drop.schedule = "schedule-1"
        try await store.createTransaction(keep)
        try await store.createTransaction(drop)

        await store.mergeTransactions(keep, drop)

        #expect(try await stored(database, "keep")?.schedule == "schedule-1")
        let scheduleMessages = try await database.dbQueueForTesting.read { db in
            try String.fetchAll(db, sql: """
            SELECT value FROM messages_crdt WHERE row = 'keep' AND column = 'schedule' ORDER BY id
            """)
        }
        #expect(scheduleMessages.last == "S:schedule-1")
        #expect(try await stored(database, "drop") == nil)
    }

    @Test
    func mergeDeletesTheTransferPartnerOfADiscardedSplitChild() async throws {
        let (store, database, tempURL) = try await makeStore()
        defer { try? FileManager.default.removeItem(at: tempURL) }
        var keep = mergeable("keep", date: 20_260_801)
        var drop = mergeable("drop", date: 20_260_809)
        keep.isParent = true
        drop.isParent = true
        var keepChild = mergeable("keep-child", categoryId: "cat-a")
        keepChild.parentId = keep.id
        var dropChild = mergeable("drop-child", payeeId: "payee-transfer-2")
        dropChild.parentId = drop.id
        dropChild.transferId = "partner"
        var partner = mergeable("partner", payeeId: "payee-transfer-1")
        partner.accountId = "acct-2"
        partner.amount = 4200
        partner.transferId = dropChild.id
        for tx in [keep, drop, keepChild, dropChild, partner] {
            try await store.createTransaction(tx)
        }

        await store.mergeTransactions(keep, drop)

        #expect(try await stored(database, "partner") == nil)
        #expect(try await database.fetchChildTransactions(parentId: drop.id).isEmpty)
        #expect(try await database.fetchChildTransactions(parentId: keep.id).map(\.id) == [keepChild.id])
        let partnerDeleted = try await database.dbQueueForTesting.read { db in
            try Int.fetchOne(db, sql: "SELECT tombstone FROM transactions WHERE id = 'partner'")
        }
        #expect(partnerDeleted == 1)
    }

    @Test
    func mergeRevalidatesCurrentRowsInsteadOfTheSelectionSnapshot() async throws {
        let (store, database, tempURL) = try await makeStore()
        defer { try? FileManager.default.removeItem(at: tempURL) }
        let first = mergeable("first", date: 20_260_801)
        let second = mergeable("second", date: 20_260_809)
        try await store.createTransaction(first)
        try await store.createTransaction(second)
        var changed = first
        changed.amount = -5000
        try database.updateTransaction(changed)

        await store.mergeTransactions(first, second)

        #expect(try await stored(database, first.id)?.amount == -5000)
        #expect(try await stored(database, second.id) != nil)
        #expect(store.error?.isEmpty == false)
    }

    @Test
    func mergeRollsBackScheduleAndDeletionWhenMessagePersistenceFails() async throws {
        let (store, database, tempURL) = try await makeStore()
        defer { try? FileManager.default.removeItem(at: tempURL) }
        let keep = mergeable("keep", date: 20_260_801)
        var drop = mergeable("drop", date: 20_260_809)
        drop.schedule = "schedule-1"
        try await store.createTransaction(keep)
        try await store.createTransaction(drop)
        try await database.dbQueueForTesting.write { db in
            try db.execute(sql: """
            CREATE TRIGGER reject_merge_message BEFORE INSERT ON messages_crdt
            BEGIN SELECT RAISE(ABORT, 'test failure'); END;
            """)
        }

        await store.mergeTransactions(keep, drop)

        #expect(try await stored(database, "keep")?.schedule == nil)
        #expect(try await stored(database, "drop")?.schedule == "schedule-1")
        #expect(store.error?.isEmpty == false)
    }

    @Test
    func mergeCarriesReconciledStateAsRequested() async throws {
        let (store, database, tempURL) = try await makeStore()
        defer { try? FileManager.default.removeItem(at: tempURL) }
        let keep = mergeable("keep", date: 20_260_801)
        var drop = mergeable("drop", date: 20_260_809, cleared: true)
        drop.reconciled = true
        try await store.createTransaction(keep)
        try await store.createTransaction(drop)

        await store.mergeTransactions(keep, drop)

        #expect(try await stored(database, "keep")?.reconciled == true)
        #expect(try await stored(database, "keep")?.cleared == true)
        #expect(try await stored(database, "drop") == nil)
        #expect(store.error == nil)
    }
}
