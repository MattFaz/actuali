import Foundation
import GRDB
import Testing
@testable import Actuali

/// End-to-end coverage for what the receipt review's Save does: the forms
/// `ReceiptImport` builds go through `BudgetStore.saveTransaction` into a
/// real database.
@MainActor
struct BudgetStoreReceiptImportTests {
    private func makeStore() async throws -> BudgetStore {
        let (database, _) = try await makeTestDatabase(TestSchema.core + ["""
        INSERT INTO accounts (id, name, offbudget) VALUES
            ('acct-card', 'Card', 0), ('acct-cash', 'Cash', 0), ('acct-off', 'Brokerage', 1);
        INSERT INTO category_groups (id, name, is_income) VALUES ('group-food', 'Food', 0);
        INSERT INTO categories (id, name, cat_group, is_income) VALUES
            ('cat-dining', 'Restaurants', 'group-food', 0),
            ('cat-grocery', 'Groceries', 'group-food', 0);
        """])
        let store = try await makeTestStore(database: database)
        store.accounts = [
            Account(id: "acct-card", name: "Card", type: .credit,
                    offBudget: false, closed: false, sortOrder: 0, balance: 0),
            Account(id: "acct-cash", name: "Cash", type: .checking,
                    offBudget: false, closed: false, sortOrder: 1, balance: 0),
            Account(id: "acct-off", name: "Brokerage", type: .investment,
                    offBudget: true, closed: false, sortOrder: 2, balance: 0),
        ]
        return store
    }

    private func item(_ name: String, _ cents: Int, _ categoryId: String?) -> ReceiptItem {
        ReceiptItem(name: name, amountCents: cents, categoryId: categoryId)
    }

    @Test func aSingleCategoryOrderIsAddedToTheChosenAccount() async throws {
        let store = try await makeStore()
        let order = ReceiptOrder(
            payee: "Seasons 52", date: 20_261_205, totalCents: 23798,
            items: [item("restaurant", 23798, "cat-dining")], tipCents: 3966
        )

        try await store.saveTransaction(ReceiptImport.newTransactionForm(
            order: order, lines: ReceiptImport.merged(ReceiptImport.itemLines(for: order)), accountId: "acct-cash"
        ))

        let saved = try #require(await store.fetchTransactions().first)
        #expect(saved.amount == -23798)
        #expect(saved.accountId == "acct-cash")
        #expect(saved.date == 20_261_205)
        #expect(saved.payeeName == "Seasons 52")
        #expect(saved.categoryId == "cat-dining")
    }

    @Test func anOrderWithoutACategoryIsStillAdded() async throws {
        let store = try await makeStore()
        let order = ReceiptOrder(payee: "Corner Shop", date: nil, totalCents: 500, items: [])

        try await store.saveTransaction(ReceiptImport.newTransactionForm(
            order: order, lines: ReceiptImport.merged(ReceiptImport.itemLines(for: order)), accountId: "acct-card"
        ))

        let saved = try #require(await store.fetchTransactions().first)
        #expect(saved.amount == -500)
        #expect(saved.categoryId == nil)
    }

    @Test func aMultiCategoryOrderIsAddedAsASplit() async throws {
        let store = try await makeStore()
        let order = ReceiptOrder(
            payee: "Target", date: 20_261_205, totalCents: 4218,
            items: [item("Bread", 1000, "cat-grocery"), item("Lunch", 3000, "cat-dining")]
        )

        try await store.saveTransaction(ReceiptImport.newTransactionForm(
            order: order, lines: ReceiptImport.merged(ReceiptImport.itemLines(for: order)), accountId: "acct-card"
        ))

        let parent = try #require(await store.fetchTransactions().first)
        #expect(parent.isParent)
        #expect(parent.amount == -4218)
    }

    /// The case from a restaurant slip: bank sync has the charge without its
    /// tip, and saving the receipt onto it writes the total and the category
    /// without disturbing the rest.
    @Test func aPendingChargeIsBroughtUpToTheReceiptsTotal() async throws {
        let store = try await makeStore()
        try await store.saveTransaction(BudgetStore.TransactionForm(
            accountId: "acct-card", type: .expense, amount: "198.32", payeeName: "SEASONS 52",
            categoryId: "cat-grocery", notes: "pending", date: Transaction.date(fromYYYYMMDD: 20_261_205),
            cleared: false
        ))
        let pending = try #require(await store.fetchTransactions().first)
        let order = ReceiptOrder(
            payee: "Seasons 52", date: 20_261_205, totalCents: 23798,
            items: [item("restaurant", 23798, "cat-dining")], tipCents: 3966
        )

        try await store.saveTransaction(
            ReceiptImport.updateForm(for: pending, order: order, lines: ReceiptImport.merged(ReceiptImport.itemLines(for: order))),
            editing: pending
        )

        let all = await store.fetchTransactions()
        #expect(all.count == 1)
        let saved = try #require(all.first)
        #expect(saved.id == pending.id)
        #expect(saved.amount == -23798)
        #expect(saved.categoryId == "cat-dining")
        #expect(saved.payeeName == "SEASONS 52")
        #expect(saved.notes == "pending")
        #expect(saved.accountId == "acct-card")
        #expect(saved.date == 20_261_205)
    }

    /// An order with one categorised and one unplaced item still saves; the
    /// unplaced share is an uncategorised split line.
    @Test func aSplitWithAnUncategorisedLineIsAdded() async throws {
        let store = try await makeStore()
        let order = ReceiptOrder(
            payee: "Target", date: 20_261_205, totalCents: 4000,
            items: [item("Bread", 1000, "cat-grocery"), item("Mystery", 3000, nil)]
        )

        try await store.saveTransaction(ReceiptImport.newTransactionForm(
            order: order, lines: ReceiptImport.merged(ReceiptImport.itemLines(for: order)), accountId: "acct-card"
        ))

        let parent = try #require(await store.fetchTransactions().first)
        #expect(parent.isParent)
        #expect(parent.amount == -4000)
    }

    private func charge(_ amount: String, to accountId: String, in store: BudgetStore) async throws {
        try await store.saveTransaction(BudgetStore.TransactionForm(
            accountId: accountId, type: .expense, amount: amount, payeeName: "AMZN Mktp",
            categoryId: nil, notes: "", date: Transaction.date(fromYYYYMMDD: 20_261_205), cleared: false
        ))
    }

    /// An off-budget transaction takes no category, which is all a receipt
    /// would add, so it is never offered as a match.
    @Test func offBudgetTransactionsAreNotMatched() async throws {
        let store = try await makeStore()
        try await charge("42.18", to: "acct-card", in: store)
        try await charge("42.18", to: "acct-off", in: store)
        let order = ReceiptOrder(payee: "Amazon", date: 20_261_205, totalCents: 4218, items: [])

        let matchable = await store.transactions(matchable: order)

        #expect(!matchable.isEmpty)
        #expect(matchable.allSatisfy { $0.accountId == "acct-card" })
    }

    /// Save reads each matched transaction again before writing to it. Once
    /// one order has split it, it is no longer a plain charge, so a second
    /// order can't split it again.
    @Test func aTransactionIsReadAsItIsNowBeforeAnOrderIsWrittenToIt() async throws {
        let store = try await makeStore()
        try await charge("40.00", to: "acct-card", in: store)
        let plain = try #require(await store.fetchTransactions().first)
        let order = ReceiptOrder(
            payee: "Target", date: 20_261_205, totalCents: 4000,
            items: [item("Bread", 1000, "cat-grocery"), item("Lunch", 3000, "cat-dining")]
        )
        #expect(try ReceiptImport.isPlainCharge(#require(await store.currentTransaction(id: plain.id))))

        try await store.saveTransaction(
            ReceiptImport.updateForm(for: plain, order: order, lines: ReceiptImport.merged(ReceiptImport.itemLines(for: order))),
            editing: plain
        )

        let now = try #require(await store.currentTransaction(id: plain.id))
        #expect(now.isParent)
        #expect(!ReceiptImport.isPlainCharge(now))
        #expect(try await store.currentTransaction(id: "missing") == nil)
    }

    /// Saving from photos says what it did in the app's toast.
    @Test func aNoticeIsShownAsTheToast() async throws {
        let store = try await makeStore()

        store.showNotice("Updated: 2 · Added: 1")

        #expect(store.schedulePostNotice == "Updated: 2 · Added: 1")
    }
}
