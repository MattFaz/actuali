import Testing
@testable import Actuali

/// `BudgetMonth.hasBudgetedAmounts` decides whether copying last month,
/// zeroing or overwriting a month asks first.
struct BudgetMonthBudgetedAmountsTests {
    private func category(budgeted: Int) -> CategoryBudget {
        CategoryBudget(
            month: "2026-07", categoryId: "food", categoryName: "Food", groupId: "g1", groupName: "Everyday",
            groupSortOrder: 0, categorySortOrder: 0, budgeted: budgeted, spent: -500, available: budgeted - 500,
            carryover: 0
        )
    }

    private func income(budgeted: Int) -> IncomeCategory {
        IncomeCategory(
            month: "2026-07", categoryId: "pay", categoryName: "Pay", groupName: "Income",
            sortOrder: 0, budgeted: budgeted, received: 90000
        )
    }

    @Test func spendingAloneIsNotABudgetedAmount() {
        #expect(!BudgetMonth(month: "2026-07", categoryBudgets: [category(budgeted: 0)], toBudget: 0).hasBudgetedAmounts)
    }

    @Test(arguments: [100, -100])
    func anyNonZeroAmountCounts(_ amount: Int) {
        #expect(BudgetMonth(month: "2026-07", categoryBudgets: [category(budgeted: amount)], toBudget: 0).hasBudgetedAmounts)
    }

    @Test func hiddenCategoriesCountBecauseZeroingClearsThemToo() {
        let month = BudgetMonth(
            month: "2026-07", categoryBudgets: [], toBudget: 0, hiddenCategoryBudgets: [category(budgeted: 100)]
        )
        #expect(month.hasBudgetedAmounts)
    }

    @Test func incomeCountsOnlyInTrackingBudgets() {
        let tracking = BudgetMonth(month: "2026-07", categoryBudgets: [], incomeCategories: [income(budgeted: 100)])
        let envelope = BudgetMonth(
            month: "2026-07", categoryBudgets: [], incomeCategories: [income(budgeted: 100)], toBudget: 0
        )
        #expect(tracking.hasBudgetedAmounts)
        #expect(!envelope.hasBudgetedAmounts)
    }
}
