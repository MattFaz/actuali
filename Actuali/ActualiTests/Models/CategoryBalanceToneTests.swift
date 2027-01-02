import SwiftUI
import Testing
@testable import Actuali

/// The widgets draw a category's Available amount in the tone the app sends.
/// Without one they use the shared no-goal rule, never a rule of their own.
struct CategoryBalanceToneTests {
    private func balance(available: Int, tone: CategoryBalanceTone?) -> WidgetCategoryBalance {
        WidgetCategoryBalance(
            id: "fun", name: "Fun Money", available: available, formattedAvailable: "$\(available)",
            amountTone: tone
        )
    }

    private func category(available: Int) -> CategoryBudget {
        CategoryBudget(
            month: "2026-08", categoryId: "fun", categoryName: "Fun Money",
            groupId: "g1", groupName: "Everyday", groupSortOrder: 0, categorySortOrder: 0,
            budgeted: 5000, spent: available - 5000, available: available, carryover: 0
        )
    }

    /// The tone the app sends is what `balanceColor` shows in the Budget tab,
    /// the same in both styles.
    @Test func balanceToneFollowsTheBudgetTab() {
        #expect(balanceTone(category(available: -100), goalsEnabled: false) == .overspent)
        #expect(balanceTone(category(available: 0), goalsEnabled: false) == .muted)
        #expect(balanceTone(category(available: 100), goalsEnabled: false) == .positive)

        var underfunded = category(available: 5000)
        underfunded.goal = 10000
        #expect(balanceTone(underfunded, goalsEnabled: true) == .warning)
        #expect(balanceTone(underfunded, goalsEnabled: false) == .positive)
    }

    @Test func balanceToneUsesTheRoundedAmountOnlyWhenDecimalsAreHidden() {
        #expect(
            balanceTone(category(available: -47), goalsEnabled: false, hideDecimalPlaces: true) == .muted
        )
        #expect(balanceTone(category(available: -47), goalsEnabled: false) == .overspent)
        #expect(
            balanceTone(category(available: 47), goalsEnabled: false, hideDecimalPlaces: true) == .muted
        )
        #expect(
            balanceTone(category(available: 63), goalsEnabled: false, hideDecimalPlaces: true) == .positive
        )
        #expect(
            balanceTone(category(available: -63), goalsEnabled: false, hideDecimalPlaces: true) == .overspent
        )
    }

    /// A goal's progress colors the balance as Actua does: amber while it is
    /// funded, blue once past it, and gray at zero unless a goal is still in progress.
    @Test func goalProgressSetsTheTone() {
        var past = category(available: 5000)
        past.goal = 2000
        #expect(balanceTone(past, goalsEnabled: true) == .overfunded)

        var reached = category(available: 5000)
        reached.goal = 5000
        #expect(balanceTone(reached, goalsEnabled: true) == .positive)

        var empty = category(available: 0)
        empty.goal = 10000
        #expect(balanceTone(empty, goalsEnabled: true) == .warning)
    }

    @Test func tonesMapToTheStatusColors() {
        #expect(CategoryBalanceTone.overfunded.color(hidden: false) == CategoryProgressState.goalOverfunded.tint)
        #expect(CategoryBalanceTone.overspent.color(hidden: false) == CategoryProgressState.overspent.tint)
        #expect(CategoryBalanceTone.warning.color(hidden: false) == CategoryProgressState.goalInProgress.tint)
        #expect(CategoryBalanceTone.positive.color(hidden: false) == CategoryProgressState.funded.tint)
        #expect(CategoryBalanceTone.muted.color(hidden: false) == .secondary)
    }

    /// The mask must not leak the sign through the color.
    @Test func everyToneIsNeutralWhenHidden() {
        for tone in [CategoryBalanceTone.overspent, .warning, .overfunded, .positive, .muted] {
            #expect(tone.color(hidden: true) == .primary)
        }
    }

    @Test func availableColorIsTheToneTheAppSent() {
        #expect(balance(available: 0, tone: .muted).availableColor(hidden: false) == .secondary)
        #expect(balance(available: 5000, tone: .warning).availableColor(hidden: false) == CategoryProgressState.goalInProgress.tint)
    }

    /// A snapshot written before the app sent a tone keeps the no-goal colors
    /// until the app's next refresh, so an overspent amount stays red.
    @Test func withoutAToneTheAmountFollowsTheNoGoalRule() {
        #expect(balance(available: -100, tone: nil).availableColor(hidden: false) == CategoryProgressState.overspent.tint)
        #expect(balance(available: 0, tone: nil).availableColor(hidden: false) == .secondary)
        #expect(balance(available: 100, tone: nil).availableColor(hidden: false) == CategoryProgressState.funded.tint)
    }

    @Test func hiddenBalancesStayNeutral() {
        #expect(balance(available: -100, tone: .overspent).availableColor(hidden: true) == .primary)
        #expect(balance(available: -100, tone: nil).availableColor(hidden: true) == .primary)
    }
}
