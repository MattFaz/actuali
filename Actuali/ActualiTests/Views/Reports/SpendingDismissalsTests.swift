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
}
