import Foundation
import Testing
@testable import Actuali

@MainActor
struct BudgetDatabaseGoalProgressTests {
    private func makeDatabase() async throws -> (BudgetDatabase, URL) {
        try await makeTestDatabase(
            TestSchema.transactions, TestSchema.categories, TestSchema.categoryGroups,
            TestSchema.categoryMapping, TestSchema.accounts, TestSchema.notes, TestSchema.zeroBudgets,
            """
            INSERT INTO category_groups (id, name) VALUES ('grp-1', 'Daily');
            INSERT INTO categories (id, name, cat_group) VALUES
                ('cat-trip', 'Trip', 'grp-1'),
                ('cat-food', 'Food', 'grp-1'),
                ('cat-plain', 'Plain', 'grp-1');
            INSERT INTO category_mapping (id, transferId) VALUES
                ('cat-trip', 'cat-trip'), ('cat-food', 'cat-food'), ('cat-plain', 'cat-plain');
            INSERT INTO notes (id, note) VALUES
                ('cat-trip', '#goal 800'),
                ('cat-food', '#template 300 by 2030-12');
            """
        )
    }

    @Test func budgetMonthCarriesEachCategorysGoalTarget() async throws {
        let (database, path) = try await makeDatabase()
        defer { cleanup(path) }

        let month = try await database.fetchBudgetMonth(month: "2026-07")
        let trip = try #require(month.categoryBudgets.first { $0.categoryId == "cat-trip" })
        let food = try #require(month.categoryBudgets.first { $0.categoryId == "cat-food" })
        let plain = try #require(month.categoryBudgets.first { $0.categoryId == "cat-plain" })

        #expect(trip.goalTarget == GoalProgressTarget(mode: .balance, balanceGoal: 80000))
        #expect(food.goalTarget == GoalProgressTarget(mode: .monthlyRequest, balanceGoal: 30000))
        #expect(plain.goalTarget == nil)
    }
}
