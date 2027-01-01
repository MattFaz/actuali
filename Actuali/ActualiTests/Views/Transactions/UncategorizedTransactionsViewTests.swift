import Testing
@testable import Actuali

struct UncategorizedTransactionsViewTests {
    private func transaction(_ id: String, reconciled: Bool = false) -> Transaction {
        Transaction(
            id: id,
            accountId: "acct-1",
            date: 20_261_231,
            amount: -2500,
            payeeId: nil,
            payeeName: nil,
            categoryId: nil,
            categoryName: nil,
            notes: nil,
            cleared: false,
            reconciled: reconciled,
            transferId: nil,
            isParent: false,
            parentId: nil,
            tombstone: false,
            sortOrder: 0
        )
    }

    @Test func splitRequiresOneEditableRegularTransaction() {
        let ordinary = transaction("ordinary")
        #expect(UncategorizedTransactionsView.canSplitSelectedTransactions([ordinary]))
        #expect(!UncategorizedTransactionsView.canSplitSelectedTransactions([]))
        #expect(!UncategorizedTransactionsView.canSplitSelectedTransactions([
            ordinary, transaction("another"),
        ]))

        var splitChild = transaction("split-child")
        splitChild.parentId = "split-parent"
        #expect(!UncategorizedTransactionsView.canSplitSelectedTransactions([splitChild]))

        var splitParent = transaction("split-parent")
        splitParent.isParent = true
        #expect(!UncategorizedTransactionsView.canSplitSelectedTransactions([splitParent]))

        var transfer = transaction("transfer")
        transfer.transferId = "other-leg"
        transfer.transferAcct = "acct-2"
        #expect(!UncategorizedTransactionsView.canSplitSelectedTransactions([transfer]))

        #expect(!UncategorizedTransactionsView.canSplitSelectedTransactions([
            transaction("reconciled", reconciled: true),
        ]))
    }
}
