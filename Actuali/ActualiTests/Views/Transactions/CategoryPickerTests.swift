import SwiftUI
import Testing
@testable import Actuali

/// The picker follows the Budget tab: expense groups keep their stored order,
/// income groups move to the bottom.
struct CategoryPickerTests {
    private func cat(_ id: String, group: String = "food", hidden: Bool = false) -> Actuali.Category {
        Actuali.Category(id: id, name: id, groupId: group, isIncome: false, hidden: hidden, sortOrder: 0)
    }

    @Test func suggestionsLeadWithThePassedSuggestionThenRecentsEachOnce() {
        let groups = [
            CategoryGroup(id: "food", name: "Food", isIncome: false, hidden: false, sortOrder: 1,
                          categories: [cat("a"), cat("b"), cat("c"), cat("d"), cat("secret", hidden: true)]),
            CategoryGroup(id: "old", name: "Old", isIncome: false, hidden: true, sortOrder: 2,
                          categories: [cat("archived", group: "old")]),
        ]
        let suggested = CategoryPickerView.suggestions(
            cat("b"),
            recentIds: ["gone", "secret", "b", "archived", "c", "a", "d"],
            in: groups
        )
        #expect(suggested.map(\.id) == ["b", "c", "a"])
        #expect(CategoryPickerView.suggestions(nil, recentIds: [], in: groups).isEmpty)
    }

    @Test func recentIncomeIsNotSuggestedButThePayeesOwnIncomeIs() {
        let groups = [
            CategoryGroup(id: "food", name: "Food", isIncome: false, hidden: false, sortOrder: 1,
                          categories: [cat("a")]),
            CategoryGroup(id: "income", name: "Income", isIncome: true, hidden: false, sortOrder: 2,
                          categories: [cat("salary", group: "income")]),
        ]
        #expect(CategoryPickerView.suggestions(nil, recentIds: ["salary", "a"], in: groups).map(\.id) == ["a"])
        #expect(CategoryPickerView.suggestions(cat("salary", group: "income"), recentIds: ["salary", "a"], in: groups)
            .map(\.id) == ["salary", "a"])
    }

    @Test func movesIncomeGroupsToTheEndWithoutReorderingTheRest() {
        let groups = [
            CategoryGroup(
                id: "bills",
                name: "Bills",
                isIncome: false,
                hidden: false,
                sortOrder: 1,
                categories: []
            ),
            CategoryGroup(
                id: "income",
                name: "Income",
                isIncome: true,
                hidden: false,
                sortOrder: 2,
                categories: []
            ),
            CategoryGroup(
                id: "food",
                name: "Food",
                isIncome: false,
                hidden: false,
                sortOrder: 3,
                categories: []
            ),
            CategoryGroup(
                id: "other-income",
                name: "Other Income",
                isIncome: true,
                hidden: false,
                sortOrder: 4,
                categories: []
            ),
        ]

        #expect(
            CategoryPickerView.incomeLast(groups).map(\.id)
                == ["bills", "food", "income", "other-income"]
        )
    }

    @Test func keepsTheOrderWhenNoGroupIsIncome() {
        let groups = [
            CategoryGroup(
                id: "bills",
                name: "Bills",
                isIncome: false,
                hidden: false,
                sortOrder: 2,
                categories: []
            ),
            CategoryGroup(
                id: "food",
                name: "Food",
                isIncome: false,
                hidden: false,
                sortOrder: 1,
                categories: []
            ),
        ]

        #expect(CategoryPickerView.incomeLast(groups).map(\.id) == ["bills", "food"])
        #expect(CategoryPickerView.incomeLast([]).isEmpty)
    }

    private func category(_ id: String, available: Int) -> CategoryBudget {
        CategoryBudget(
            month: "2026-11",
            categoryId: id,
            categoryName: id,
            groupId: "group",
            groupName: "Group",
            groupSortOrder: 0,
            categorySortOrder: 0,
            budgeted: 0,
            spent: 0,
            available: available,
            carryover: 0,
            goal: nil
        )
    }

    @Test func balancesComeFromTheBudgetMonthByCategory() {
        let budget = BudgetMonth(
            month: "2026-11",
            categoryBudgets: [category("food", available: 51250), category("fun", available: -3000)]
        )

        #expect(CategoryPickerView.availableBalances(in: budget) == ["food": 51250, "fun": -3000])
    }

    @Test func hiddenCategoriesKeepTheirBalance() {
        let budget = BudgetMonth(
            month: "2026-11",
            categoryBudgets: [category("food", available: 100)],
            hiddenCategoryBudgets: [category("old", available: -200)]
        )

        #expect(CategoryPickerView.availableBalances(in: budget) == ["food": 100, "old": -200])
    }

    @Test func noBudgetMeansNoBalances() {
        #expect(CategoryPickerView.availableBalances(in: nil).isEmpty)
    }

    /// The category search field is UIKit; on its own it must still be one
    /// line of text tall like a SwiftUI `TextField`, not as tall as it is
    /// offered. Measured bare: the bar's 44 pt minimum would hide a regression.
    @MainActor @Test func searchFieldIsOneLineTall() {
        func height(_ field: some View) -> CGFloat {
            UIHostingController(rootView: field).sizeThatFits(in: CGSize(width: 390, height: 844)).height
        }
        let swiftUIHeight = height(TextField("Search payees", text: .constant("")))
        let categoryHeight = height(CategorySearchField(text: .constant(""), isFocused: .constant(false)))

        #expect(abs(categoryHeight - swiftUIHeight) <= 4)
    }

    /// The balance column is held only while balances are on their way: not
    /// in the flows that show none, and not once they have loaded.
    @Test func balanceColumnIsHeldOnlyUntilBalancesLoad() {
        #expect(CategoryPickerView.awaitsBalances(month: "2026-12", loaded: [:]))
        #expect(!CategoryPickerView.awaitsBalances(month: "2026-12", loaded: ["food": 100]))
        #expect(!CategoryPickerView.awaitsBalances(month: nil, loaded: [:]))
    }
}
