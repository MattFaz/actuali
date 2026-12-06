import SwiftUI
import Testing
@testable import Actuali

/// With Hide Balances on, the Budget tab's colors and labels must not give
/// away what the mask hides (GH #913). With it off they stay as they were.
struct BudgetAmountColorTests {
    /// To Budget and Saved / Projected.
    @Test func resultIsRedBelowZeroAndGreenOtherwise() {
        #expect(budgetResultColor(-100, isMasked: false) == .red)
        #expect(budgetResultColor(0, isMasked: false) == .green)
        #expect(budgetResultColor(100, isMasked: false) == .green)
    }

    @Test func resultIsNeutralWhenMasked() {
        for amount in [-100, 0, 100] {
            #expect(budgetResultColor(amount, isMasked: true) == .primary)
        }
    }

    @Test func overbudgetedOnlyShowsBelowZeroWhileVisible() {
        #expect(showsOverbudgeted(-100, isMasked: false))
        #expect(!showsOverbudgeted(0, isMasked: false))
        #expect(!showsOverbudgeted(100, isMasked: false))
        #expect(!showsOverbudgeted(-100, isMasked: true))
    }

    /// Group totals, refunds, income, Compact's plain columns and the Budget
    /// Summary rows.
    @Test func signalColorOnlyShowsWhileVisible() {
        #expect(amountSignalColor(.red, when: true, otherwise: .secondary, isMasked: false) == .red)
        #expect(amountSignalColor(.red, when: false, otherwise: .secondary, isMasked: false) == .secondary)
        #expect(amountSignalColor(.red, when: true, otherwise: .secondary, isMasked: true) == .secondary)
        #expect(amountSignalColor(.secondary, when: true, otherwise: .primary, isMasked: true) == .primary)
    }
}
