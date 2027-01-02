import Foundation
import Testing
@testable import Actuali

/// Goal categories read their bar and status from the balance against a
/// target, as Actua on Android does.
struct CategoryGoalStatusTests {
    private func template(_ type: GoalTemplate.Kind, amount: Double? = nil, monthly: Double? = nil) -> GoalTemplate {
        var template = GoalTemplate(type: type, directive: type == .goal ? .goal : .template, priority: 0)
        template.amount = amount
        template.monthly = monthly
        template.name = "Rent"
        return template
    }

    private func target(_ templates: [GoalTemplate], scheduleCents: Int = 0) -> GoalProgressTarget {
        GoalProgressTarget(templates: templates, scheduleAmount: { _ in scheduleCents })
    }

    private func category(
        _ target: GoalProgressTarget?,
        budgeted: Int,
        available: Int,
        spent: Int = 0,
        goal: Int? = nil,
        longGoal: Bool = false
    ) -> CategoryBudget {
        CategoryBudget(
            month: "2026-07", categoryId: "c", categoryName: "Trip", groupId: "g", groupName: "G",
            groupSortOrder: 0, categorySortOrder: 0, budgeted: budgeted, spent: spent,
            available: available, carryover: 0, goal: goal, longGoal: longGoal, goalTarget: target
        )
    }

    @Test func longTermGoalMeasuresTheBalanceAgainstTheTarget() {
        let goal = target([template(.goal, amount: 1000)])
        #expect(goal.mode == .balance)
        #expect(goal.balanceGoal == 100_000)

        let part = category(goal, budgeted: 0, available: 25000)
        #expect(part.usesGoalProgress)
        #expect(part.statusState() == .goalInProgress)
        #expect(part.progressFraction(inverted: false) == 0.25)
        // A goal bar fills as it is funded, so inverting never applies.
        #expect(part.progressFraction(inverted: true) == 0.25)

        #expect(category(goal, budgeted: 0, available: 100_000).statusState() == .goalReached)
        #expect(category(goal, budgeted: 0, available: 120_000).statusState() == .goalOverfunded)
        #expect(category(goal, budgeted: 0, available: -1).statusState() == .overspent)
    }

    @Test func byDateAndScheduleTargetsTrackTheMonthsRequest() {
        let both = target([template(.by, amount: 600), template(.schedule)], scheduleCents: 20000)
        #expect(both.mode == .monthlyRequest)
        #expect(both.balanceGoal == 80000)

        // The bar fills toward the full target; the colors follow this month's request.
        let behind = category(both, budgeted: 5000, available: 40000, goal: 10000)
        #expect(behind.progressFraction(inverted: false) == 0.5)
        #expect(behind.statusState() == .goalInProgress)
        #expect(category(both, budgeted: 10000, available: 40000, goal: 10000).statusState() == .goalReached)
        #expect(category(both, budgeted: 12000, available: 40000, goal: 10000).statusState() == .goalOverfunded)
    }

    @Test func hiddenDecimalsUseDisplayedPrecisionForGoalStatus() {
        let byDate = target([template(.by, amount: 100.40)])
        let almostFunded = category(byDate, budgeted: 10049, available: 5000, goal: 10040)
        #expect(almostFunded.statusState() == .goalOverfunded)
        #expect(almostFunded.statusState(hidingDecimalPlaces: true) == .goalReached)
        #expect(almostFunded.balancePillState(hidingDecimalPlaces: true) == .goalReached)
    }

    @Test func missingMonthlyRequestUsesTheBalanceTarget() {
        let byDate = target([template(.by, amount: 300)])
        for request: Int? in [nil, 0] {
            #expect(category(byDate, budgeted: 500, available: 500, goal: request).statusState() == .goalInProgress)
            #expect(category(byDate, budgeted: 500, available: 30000, goal: request).statusState() == .goalReached)
            #expect(category(byDate, budgeted: 500, available: 30001, goal: request).statusState() == .goalOverfunded)
        }
        let missing = target([template(.schedule)])
        #expect(category(missing, budgeted: 500, available: 500).statusState() == .goalInProgress)
    }

    @Test func oversizedNotesCannotOverflowProgress() throws {
        let huge = try GoalTemplateParser.parse("#goal 999999999999999999")
        #expect(target([huge]).balanceGoal == nil)
        let large = template(.by, amount: 50_000_000_000_000_000)
        #expect(target([large, large]).balanceGoal == nil)
        var schedule = template(.schedule)
        schedule.adjustment = 1e30
        schedule.adjustmentType = .percent
        #expect(GoalTemplateSchedules.scheduleAmount(.fixed(-100), template: schedule) == 0)
    }

    @Test func otherFundingKeepsTheSpendingBar() {
        let mixed = target([template(.by, amount: 600), template(.simple, monthly: 50)])
        #expect(mixed.mode == .spending)
        let row = category(mixed, budgeted: 10000, available: 5000, spent: -5000, longGoal: true)
        #expect(!row.usesGoalProgress)
        #expect(row.statusState() == .spending)
        #expect(row.progressFraction(inverted: false) == 0.5)
    }

    @Test func aBalanceCapIsAnOptionNotFunding() {
        let capped = target([template(.by, amount: 600), template(.limit, amount: 900)])
        #expect(capped.mode == .monthlyRequest)
    }

    @Test func withoutFundingTemplatesTheSyncedFlagDecides() {
        let none = target([])
        #expect(none.mode == .undecided)
        let flagged = category(none, budgeted: 4000, available: 3000, goal: 12000, longGoal: true)
        #expect(flagged.usesGoalProgress)
        #expect(flagged.progressFraction(inverted: false) == 0.25)
        #expect(!category(nil, budgeted: 4000, available: 3000, goal: 12000).usesGoalProgress)
    }

    @Test func aGoalRowWithNothingYetStillShowsItsBar() {
        let goal = category(target([template(.goal, amount: 1000)]), budgeted: 0, available: 0)
        #expect(goal.showsProgressBar)
        #expect(!category(nil, budgeted: 0, available: 0).showsProgressBar)
    }

    @Test func goalColorsMatchActua() {
        #expect(CategoryProgressState.goalInProgress.tint != CategoryProgressState.goalReached.tint)
        #expect(CategoryProgressState.goalReached.tint == CategoryProgressState.funded.tint)
        #expect(CategoryProgressState.goalOverfunded.tint != CategoryProgressState.funded.tint)
    }
}
