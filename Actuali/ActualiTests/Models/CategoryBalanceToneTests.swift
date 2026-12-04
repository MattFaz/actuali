import SwiftUI
import Testing
@testable import Actuali

/// The widgets draw a category's Available amount in the tone the app sends,
/// and keep no color rule of their own for it.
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

    @Test func tonesMapToTheSystemColors() {
        #expect(CategoryBalanceTone.overspent.color(hidden: false) == .red)
        #expect(CategoryBalanceTone.warning.color(hidden: false) == .orange)
        #expect(CategoryBalanceTone.positive.color(hidden: false) == .green)
        #expect(CategoryBalanceTone.muted.color(hidden: false) == .secondary)
    }

    /// The mask must not leak the sign through the color.
    @Test func everyToneIsNeutralWhenHidden() {
        for tone in [CategoryBalanceTone.overspent, .warning, .positive, .muted] {
            #expect(tone.color(hidden: true) == .primary)
        }
    }

    @Test func availableColorIsTheToneTheAppSent() {
        #expect(balance(available: 0, tone: .muted).availableColor(hidden: false) == .secondary)
        #expect(balance(available: 5000, tone: .warning).availableColor(hidden: false) == .orange)
    }

    /// A snapshot written before the app sent a tone shows the amount
    /// without color until the app's next refresh.
    @Test func withoutAToneTheAmountHasNoColor() {
        for available in [-100, 0, 100] {
            #expect(balance(available: available, tone: nil).availableColor(hidden: false) == .primary)
        }
    }

    @Test func hiddenBalancesStayNeutral() {
        #expect(balance(available: -100, tone: .overspent).availableColor(hidden: true) == .primary)
    }
}
