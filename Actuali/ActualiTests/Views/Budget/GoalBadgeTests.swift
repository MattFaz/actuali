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
        category.goalTarget = GoalProgressTarget(mode: .undecided, balanceGoal: nil)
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
        #expect(store.goalBadge(for: rent, targetSymbol: "repeat")?.glyph == .symbol("repeat"))

        let previous = UserDefaults.standard.object(forKey: "showGoalIcons")
        defer { UserDefaults.standard.set(previous, forKey: "showGoalIcons") }
        store.showGoalIcons = false
        #expect(store.goalBadge(for: rent, targetSymbol: "repeat") == nil)
    }

    @Test func savedBalanceGoalsShowTheirProgress() {
        let reached = GoalBadge.make(for: category(available: 100, goal: 100, longGoal: true), targetSymbol: "repeat")
        #expect(reached?.glyph == .symbol("checkmark.circle"))
        #expect(reached?.label.key == "Goal reached")

        let past = GoalBadge.make(for: category(available: 150, goal: 100, longGoal: true), targetSymbol: "repeat")
        #expect(past?.glyph == .symbol("checkmark.circle"))
        #expect(past?.label.key == "Funded past goal")

        // A pie of what is funded, like Actua's ring; none funded is an empty one.
        #expect(GoalBadge.make(for: category(available: 40, goal: 100, longGoal: true), targetSymbol: nil)?.glyph == .ring(0.4))
        #expect(GoalBadge.make(for: category(available: 0, goal: 100, longGoal: true), targetSymbol: nil)?.glyph == .ring(0))
    }

    @Test func hiddenDecimalsUseDisplayedPrecisionForGoalBadge() {
        var almostFunded = category(available: 5_000, goal: 10_040)
        almostFunded.budgeted = 10_039

        let precise = GoalBadge.make(for: almostFunded, targetSymbol: nil)
        #expect(precise?.glyph == .ring(Double(10_039) / Double(10_040)))

        let rounded = GoalBadge.make(
            for: almostFunded,
            targetSymbol: nil,
            hideDecimalPlaces: true
        )
        #expect(rounded?.glyph == .symbol("checkmark.circle"))
        #expect(rounded?.label.key == "Goal reached")
    }

    @Test func aMonthlyGoalMeasuresWhatWasBudgeted() {
        var row = category(available: 900, goal: 100)
        row.budgeted = 25
        #expect(GoalBadge.make(for: row, targetSymbol: "repeat")?.glyph == .ring(0.25))
        row.budgeted = 100
        #expect(GoalBadge.make(for: row, targetSymbol: "repeat")?.glyph == .symbol("checkmark.circle"))
    }

    @Test func anOverspentRowShowsItsTargetKind() {
        let badge = GoalBadge.make(for: category(available: -1, goal: 100, longGoal: true), targetSymbol: "repeat")
        #expect(badge?.glyph == .symbol("repeat"))
    }

    @Test func maskedBalanceNeverRevealsGoalProgress() {
        for available in [-1, 0, 99, 100, 101] {
            let badge = GoalBadge.make(
                for: category(available: available, goal: 100, longGoal: true), targetSymbol: nil, isMasked: true
            )
            #expect(badge?.glyph == .symbol("target"))
            #expect(badge?.label.key == "Has a target")
        }
    }

    @Test func otherTargetsShowTheirKindAndPlainRowsShowNothing() {
        #expect(GoalBadge.make(for: category(available: 0, goal: nil), targetSymbol: "repeat")?.glyph == .symbol("repeat"))
        #expect(GoalBadge.make(for: category(available: 0, goal: nil), targetSymbol: nil) == nil)
    }

    @Test func templateKindsMapToSymbols() {
        #expect(BudgetStore.targetSymbol(.simple) == "repeat")
        #expect(BudgetStore.targetSymbol(.schedule) == "calendar")
        #expect(BudgetStore.targetSymbol(.by) == "calendar.badge.clock")
        #expect(BudgetStore.targetSymbol(.goal) == "target")
    }
}
