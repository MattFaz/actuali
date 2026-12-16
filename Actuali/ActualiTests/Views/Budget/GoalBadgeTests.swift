import Foundation
import Testing
@testable import Actuali

struct GoalBadgeTests {
    private func category(available: Int, goal: Int?, longGoal: Bool = false) -> CategoryBudget {
        var category = CategoryBudget(
            month: "2026-12", categoryId: "rent", categoryName: "Rent",
            groupId: "g1", groupName: "Bills", groupSortOrder: 0, categorySortOrder: 0,
            budgeted: 0, spent: 0, available: available, carryover: 0
        )
        category.goal = goal
        category.longGoal = longGoal
        return category
    }

    @Test @MainActor func badgeRequiresBothGoalSettings() async throws {
        let (database, url) = try await makeTestDatabase(
            TestSchema.preferences, TestSchema.messagesCrdt, TestSchema.messagesClock
        )
        defer { cleanup(url) }
        let store = try await makeTestStore(database: database)
        let rent = category(available: 0, goal: nil)
        #expect(store.goalBadge(for: rent, targetSymbol: "repeat") == nil)
        await store.setGoalTemplatesEnabled(true)
        #expect(store.goalBadge(for: rent, targetSymbol: "repeat")?.symbol == "repeat")

        let previous = UserDefaults.standard.object(forKey: "showGoalIcons")
        defer { UserDefaults.standard.set(previous, forKey: "showGoalIcons") }
        store.showGoalIcons = false
        #expect(store.goalBadge(for: rent, targetSymbol: "repeat") == nil)
    }

    @Test func savedBalanceGoalsShowTheirProgress() {
        for (available, symbol) in [(100, "checkmark.circle"), (40, "circle.lefthalf.filled"), (0, "circle")] {
            let badge = GoalBadge.make(
                for: category(available: available, goal: 100, longGoal: true), targetSymbol: "repeat"
            )
            #expect(badge?.symbol == symbol)
        }
    }

    @Test func maskedBalanceNeverRevealsGoalProgress() {
        for available in [-1, 0, 99, 100, 101] {
            let badge = GoalBadge.make(
                for: category(available: available, goal: 100, longGoal: true), targetSymbol: nil, isMasked: true
            )
            #expect(badge?.symbol == "target")
            #expect(badge?.label.key == "Has a target")
        }
    }

    @Test func otherTargetsShowTheirKindAndPlainRowsShowNothing() {
        #expect(GoalBadge.make(for: category(available: 0, goal: nil), targetSymbol: "repeat")?.symbol == "repeat")
        #expect(GoalBadge.make(for: category(available: 0, goal: 100), targetSymbol: nil)?.symbol == "target")
        #expect(GoalBadge.make(for: category(available: 0, goal: nil), targetSymbol: nil) == nil)
    }

    @Test func templateKindsMapToSymbols() {
        #expect(BudgetStore.targetSymbol(.simple) == "repeat")
        #expect(BudgetStore.targetSymbol(.schedule) == "calendar")
        #expect(BudgetStore.targetSymbol(.by) == "calendar.badge.clock")
        #expect(BudgetStore.targetSymbol(.goal) == "target")
    }
}
