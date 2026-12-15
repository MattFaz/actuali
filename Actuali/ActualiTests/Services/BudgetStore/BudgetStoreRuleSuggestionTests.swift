import Foundation
import Testing
@testable import Actuali

@MainActor
struct BudgetStoreRuleSuggestionTests {
    @Test func payeeHistoryExcludesChildrenWithoutLiveParents() async throws {
        let (database, path) = try await makeTestDatabase(TestSchema.core + ["""
        INSERT INTO transactions (id, acct, description, amount, date, isParent, isChild, parent_id, tombstone) VALUES
            ('deleted', 'a', 'shop', -500, 20261201, 1, 0, NULL, 1),
            ('inherited', 'a', NULL, -500, 20261201, 0, 1, 'deleted', 0),
            ('orphan', 'a', 'shop', -600, 20261202, 0, 1, 'missing', 0),
            ('live', 'a', 'shop', -700, 20261203, 0, 0, NULL, 0);
        """])
        defer { cleanup(path) }
        let rows = try await database.fetchTransactions(payeeIds: ["shop"])
        #expect(rows.map(\.id) == ["live"])
    }

    @Test func suggestionIsReadOnlyUntilSavedAndThenDisappears() async throws {
        let (database, url) = try await makeTestDatabase(TestSchema.core + [TestSchema.rules, """
        INSERT INTO transactions (id, acct, description, category, amount, date) VALUES
            ('1', 'a', 'shop', 'food', -500, 20261201),
            ('2', 'a', 'shop', 'food', -600, 20261202),
            ('3', 'a', 'shop', 'food', -700, 20261203),
            ('4', 'a', 'shop', 'other', -800, 20261204);
        """])
        defer { try? FileManager.default.removeItem(at: url) }
        let store = try await makeTestStore(database: database)
        let budgetId = UUID().uuidString
        let previous = store.currentBudgetId
        store.currentBudgetId = budgetId
        let history = HistoryStore()
        defer {
            history.clearPersistedActions(budgetID: budgetId)
            store.currentBudgetId = previous
        }
        store.payees = [Payee(id: "shop", name: "Shop")]
        let food = Category(id: "food", name: "Food", groupId: "g", isIncome: false, hidden: false, sortOrder: 0)
        store.categoryGroups = [CategoryGroup(id: "g", name: "Expenses", isIncome: false, hidden: false,
                                              sortOrder: 0, categories: [food])]
        let rows = try await database.fetchTransactions(ids: ["1", "2", "3"])
        let before = rows.map { row in
            var old = row
            old.categoryId = nil
            return old
        }
        history.recordSnapshots(budgetID: budgetId, kind: .edited, before: before, after: rows)
        // An unedited purchase in another category rules out a blanket rule.
        #expect(await store.ruleSuggestions().isEmpty)
        var other = try #require(try await database.fetchTransaction(id: "4"))
        other.categoryId = nil
        try database.updateTransaction(other)
        let parent = Transaction(id: "split", accountId: "a", date: 20_261_205, amount: -900,
                                 payeeId: "shop", cleared: true, reconciled: false, isParent: true, tombstone: false)
        try database.insertTransaction(parent)
        var child = Transaction(id: "line", accountId: "a", date: parent.date, amount: parent.amount,
                                payeeId: "shop", categoryId: "other", cleared: true, reconciled: false,
                                isParent: false, parentId: parent.id, tombstone: false)
        try database.insertTransaction(child)
        #expect(await store.ruleSuggestions().isEmpty)
        #expect(try await database.fetchTransactions(ids: [child.id]).isEmpty)
        // Web-created split lines can inherit the payee from the parent.
        child.payeeId = nil
        try database.updateTransaction(child)
        #expect(await store.ruleSuggestions().isEmpty)
        child.payeeId = "another-shop"
        try database.updateTransaction(child)
        #expect(await store.ruleSuggestions().count == 1)
        child.payeeId = nil
        child.categoryId = "food"
        try database.updateTransaction(child)
        let suggestions = await store.ruleSuggestions()
        let suggestion = try #require(suggestions.first)
        #expect(suggestion.examples == rows)
        #expect(try database.fetchRules().isEmpty)
        let inbox = SmartInboxItem(transaction: rows[0], suggestion: .rule(food))
        let key = "smartInbox.dismissed." + budgetId
        defer { UserDefaults.standard.removeObject(forKey: key) }
        inbox.dismiss(in: budgetId)
        #expect(await store.ruleSuggestions().isEmpty)
        UserDefaults.standard.removeObject(forKey: key)
        #expect(await store.ruleSuggestions().count == 1)
        try await store.saveRule(suggestion.draft())
        #expect(await store.ruleSuggestions().isEmpty)
        #expect(try database.fetchRules().count == 1)
    }
}
