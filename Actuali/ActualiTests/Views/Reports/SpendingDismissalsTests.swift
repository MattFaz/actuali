import Foundation
import Testing
@testable import Actuali

struct SpendingDismissalsTests {
    @Test func persistsOnlyForThisBudgetAndMonth() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let saved = SpendingDismissals(budgetId: "a", month: 202_601, defaults: defaults)
        saved.dismiss("category.a")
        saved.dismiss("transaction.b")
        #expect(SpendingDismissals(budgetId: "a", month: 202_601, defaults: defaults).ids == ["category.a", "transaction.b"])
        #expect(SpendingDismissals(budgetId: "a", month: 202_602, defaults: defaults).ids.isEmpty)
        #expect(SpendingDismissals(budgetId: "b", month: 202_601, defaults: defaults).ids.isEmpty)
    }

    @Test func dismissingTheCardAlertHidesItOnTheNextLoad() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SpendingDismissals(budgetId: "a", month: 202_601, defaults: defaults)
        let loaded = [
            UnusualSpending(id: "category.c", name: "Food", transactionDate: nil, amount: 2000, median: 1000),
            UnusualSpending(id: "transaction.t", name: "Cafe", transactionDate: 20_260_114, amount: 2000, median: 1000),
        ]
        var card = store.visible(loaded)
        store.dismissFirst(of: &card)
        #expect(card.map(\.id) == ["transaction.t"])
        #expect(store.visible(loaded).map(\.id) == ["transaction.t"])
        #expect(SpendingDismissals(budgetId: "a", month: 202_602, defaults: defaults).visible(loaded) == loaded)
        store.dismissFirst(of: &card)
        store.dismissFirst(of: &card)
        #expect(card.isEmpty && store.visible(loaded).isEmpty)
    }
}
