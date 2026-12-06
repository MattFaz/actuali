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
    /// sit under its own account, rows in the order fetched.
    @Test func importedRowsGroupByAccountInFetchedOrder() {
        let fetched = [makeTxn("a", account: "x"), makeTxn("b", account: "y"), makeTxn("c", account: "x")]
        let groups = PendingImportsView.groupedByAccount(fetched, accountOrder: ["x", "y"])
        #expect(groups.map(\.accountId) == ["x", "y"])
        #expect(groups.map { $0.transactions.map(\.id) } == [["a", "c"], ["b"]])
        #expect(PendingImportsView.groupedByAccount([], accountOrder: ["x"]).isEmpty)
    }

    /// Sections follow the Accounts list, not whose transaction is newest,
    /// so marking a section's newest row reviewed doesn't move it past
    /// another; an account missing from the list goes last.
    @Test func sectionsHoldTheirPlaceAsRowsAreReviewed() {
        // Newest first, as fetched: x's newest row is the newest of all.
        let fetched = [makeTxn("a", account: "x"), makeTxn("b", account: "y"), makeTxn("c", account: "x")]
        let order = ["x", "y"]
        #expect(PendingImportsView.groupedByAccount(fetched, accountOrder: order).map(\.accountId) == ["x", "y"])

        // With "a" reviewed, y's row is now the newest; x stays first.
        let afterReview = PendingImportsView.stillUnreviewed(fetched, marks: ["b": "y", "c": "x"])
        #expect(PendingImportsView.groupedByAccount(afterReview, accountOrder: order).map(\.accountId) == ["x", "y"])

        // Accounts missing from the order go last, in the order fetched.
        let unlisted = fetched + [makeTxn("d", account: "z"), makeTxn("e", account: "w"), makeTxn("f", account: "z")]
        #expect(PendingImportsView.groupedByAccount(unlisted, accountOrder: ["y", "x"]).map(\.accountId) == ["y", "x", "z", "w"])
    }

    /// The Accounts list puts ungrouped accounts before grouped ones and
    /// off-budget after on-budget, whatever order the store holds them in.
    @Test func sectionOrderFollowsTheAccountsListsGroups() {
        func account(_ id: String, offBudget: Bool = false, closed: Bool = false, group: String? = nil) -> Account {
            Account(id: id, name: id, type: .checking, offBudget: offBudget, closed: closed, sortOrder: 0, groupId: group, balance: 0)
        }
        let accounts = [
            account("grouped", group: "g"), account("off", offBudget: true), account("closed", closed: true), account("loose"),
        ]
        let groups = [AccountGroup(id: "g", name: "G", sortOrder: 0, tombstone: false)]
        #expect(PendingImportsView.accountsListOrder(accounts, groups: groups) == ["loose", "grouped", "off"])
    }
}
