import Testing
@testable import Actuali

struct PendingImportsStillUnreviewedTests {
    private func makeTxn(_ id: String, account: String = "acct-1") -> Transaction {
        Transaction(
            id: id,
            accountId: account,
            date: 20_261_119,
            amount: -1000,
            payeeId: nil,
            payeeName: nil,
            categoryId: nil,
            categoryName: nil,
            notes: nil,
            cleared: false,
            reconciled: false,
            transferId: nil,
            isParent: false,
            parentId: nil,
            tombstone: false,
            sortOrder: nil,
            importedPayee: nil
        )
    }

    /// The Imported list is fetched once per data change, so a row swiped
    /// Reviewed has to leave by its mark, in the order the list was in.
    @Test func aRowLeavesTheListOnceItsMarkIsCleared() {
        let fetched = ["a", "b", "c"].map { makeTxn($0) }
        let shown = PendingImportsView.stillUnreviewed(fetched, marks: ["c": "acct-1", "a": "acct-1"])
        #expect(shown.map(\.id) == ["a", "c"])
        #expect(PendingImportsView.stillUnreviewed(fetched, marks: [:]).isEmpty)
    }

    /// The account is named once, in a section header, so every row has to
    /// sit under its own account without the list being reordered.
    @Test func importedRowsGroupByAccountInFetchedOrder() {
        let fetched = [makeTxn("a", account: "x"), makeTxn("b", account: "y"), makeTxn("c", account: "x")]
        let groups = PendingImportsView.groupedByAccount(fetched)
        #expect(groups.map(\.accountId) == ["x", "y"])
        #expect(groups.map { $0.transactions.map(\.id) } == [["a", "c"], ["b"]])
        #expect(PendingImportsView.groupedByAccount([]).isEmpty)
    }
}
