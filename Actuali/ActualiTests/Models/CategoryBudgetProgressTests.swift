import Foundation
import Testing
@testable import Actuali

struct CategoryBudgetProgressTests {
    private var actualiBundle: Bundle {
        Bundle(identifier: "com.mfazz.ActualiOS")!
    }

    private func makeCategory(
        id: String = "cat1",
        groupId: String = "g1",
        budgeted: Int,
        spent: Int,
        available: Int,
        carryover: Int = 0
    ) -> CategoryBudget {
        CategoryBudget(
            month: "2026-07",
            categoryId: id,
            categoryName: "Groceries",
            groupId: groupId,
            groupName: "Everyday",
            groupSortOrder: 0,
            categorySortOrder: 0,
            budgeted: budgeted,
            spent: spent,
            available: available,
            carryover: carryover
        )
    }

    @Test func halfSpentIsHalfFull() {
        let category = makeCategory(budgeted: 10000, spent: -5000, available: 5000)
        #expect(category.progressFraction == 0.5)
    }

    @Test func nothingSpentIsEmpty() {
        let category = makeCategory(budgeted: 10000, spent: 0, available: 10000)
        #expect(category.progressFraction == 0.0)
    }

    @Test func inverseProgressFollowsTheFlag() {
        let funded = makeCategory(budgeted: 10000, spent: 0, available: 10000)
        let quarterSpent = makeCategory(budgeted: 10000, spent: -2500, available: 7500)
        let fullySpent = makeCategory(budgeted: 10000, spent: -10000, available: 0)
        let overspent = makeCategory(budgeted: 10000, spent: -12000, available: -2000)

        #expect(funded.progressFraction(inverted: false) == 0.0)
        #expect(funded.progressFraction(inverted: true) == 1.0)
        #expect(quarterSpent.progressFraction(inverted: false) == 0.25)
        #expect(quarterSpent.progressFraction(inverted: true) == 0.75)
        #expect(fullySpent.progressFraction(inverted: true) == 0.0)
        #expect(overspent.progressFraction(inverted: true) == 0.0)
    }

    @Test func inverseProgressHandlesZeroCapacity() {
        let category = makeCategory(
            budgeted: 10000,
            spent: 0,
            available: 0,
            carryover: -10000
        )

        #expect(category.progressFraction(inverted: false) == 0.0)
        #expect(category.progressFraction(inverted: true) == 0.0)
    }

    @Test func overspentIsCappedAtFull() {
        let category = makeCategory(budgeted: 10000, spent: -12000, available: -2000)
        #expect(category.progressFraction == 1.0)
    }

    @Test func spendingWithNoBudgetIsFull() {
        let category = makeCategory(budgeted: 0, spent: -3000, available: -3000)
        #expect(category.progressFraction == 1.0)
    }

    @Test func carryoverCountsTowardCapacity() {
        // Nothing budgeted this month, but carryover leaves 5000 available
        // after spending 5000: the bar should read half, matching the
        // displayed Available amount.
        let category = makeCategory(budgeted: 0, spent: -5000, available: 5000, carryover: 10000)
        #expect(category.progressFraction == 0.5)
    }

    @Test func zeroActivityHasNoFraction() {
        let category = makeCategory(budgeted: 0, spent: 0, available: 0)
        #expect(category.progressFraction == 0.0)
    }

    @Test func barHiddenWhenNoBudgetAndNoSpending() {
        let category = makeCategory(budgeted: 0, spent: 0, available: 0)
        #expect(!category.showsProgressBar)
    }

    @Test func barShownWhenBudgeted() {
        let category = makeCategory(budgeted: 10000, spent: 0, available: 10000)
        #expect(category.showsProgressBar)
    }

    @Test func barShownWhenSpendingWithoutBudget() {
        let category = makeCategory(budgeted: 0, spent: -3000, available: -3000)
        #expect(category.showsProgressBar)
    }

    @Test func progressStatesDistinguishActionableCategoryConditions() {
        #expect(makeCategory(budgeted: 0, spent: 0, available: 0).progressState() == .unassigned)
        #expect(makeCategory(budgeted: 10000, spent: 0, available: 10000).progressState() == .funded)
        #expect(makeCategory(budgeted: 10000, spent: -4000, available: 6000).progressState() == .spending)
        #expect(makeCategory(budgeted: 10000, spent: -10000, available: 0).progressState() == .spent)
        #expect(makeCategory(budgeted: 10000, spent: -12000, available: -2000).progressState() == .overspent)
    }

    @Test func progressAccessibilityLabelUsesTheDisplayedStatus() {
        let slightlyOverspent = makeCategory(budgeted: 10000, spent: -10047, available: -47)
        let locale = Locale(identifier: "en_US")

        #expect(slightlyOverspent.progressAccessibilityLabel(locale: locale).hasPrefix("Overspent"))
        #expect(
            slightlyOverspent.progressAccessibilityLabel(
                locale: locale,
                hidingDecimalPlaces: true
            ).hasPrefix("Fully spent")
        )
    }

    @Test func displayProgressStateUsesWholeUnitsWithoutChangingFinancialState() {
        let slightlyOverspent = makeCategory(budgeted: 10000, spent: -10047, available: -47)
        #expect(slightlyOverspent.isOverspent)
        #expect(slightlyOverspent.progressState() == .overspent)
        #expect(slightlyOverspent.progressState(hidingDecimalPlaces: true) == .spent)
        #expect(slightlyOverspent.statusState(hidingDecimalPlaces: true) == .spent)

        let roundingBoundary = makeCategory(budgeted: 10000, spent: -10050, available: -50)
        #expect(roundingBoundary.progressState(hidingDecimalPlaces: true) == .overspent)

        let positiveBoundary = makeCategory(budgeted: 10000, spent: 0, available: 50)
        #expect(positiveBoundary.progressState(hidingDecimalPlaces: true) == .funded)
        #expect(positiveBoundary.displayedAvailable(hidingDecimalPlaces: true) == 100)
    }

    @Test func progressStatusesStayLocalizedAcrossSupportedLocales() {
        let expected: [String: [String]] = [
            "en_US": ["Overspent", "Fully spent", "Partially spent", "Funded", "No money assigned"],
            "fr_FR": ["Dépassement", "Entièrement dépensé", "Partiellement dépensé", "Financé", "Aucun argent attribué"],
            "es_ES": ["Excedido", "Totalmente gastado", "Parcialmente gastado", "Financiado", "Sin dinero asignado"],
            "pt_BR": ["Excedido", "Totalmente gasto", "Parcialmente gasto", "Financiado", "Nenhum dinheiro atribuído"],
            "de_DE": ["Überzogen", "Vollständig ausgegeben", "Teilweise ausgegeben", "Finanziert", "Kein Geld zugewiesen"],
            "it_IT": ["In eccesso", "Speso interamente", "Speso parzialmente", "Finanziato", "Nessun importo assegnato"],
            "nl_NL": ["Overschreden", "Volledig uitgegeven", "Gedeeltelijk uitgegeven", "Gefinancierd", "Geen geld toegewezen"],
        ]
        let states: [CategoryProgressState] = [.overspent, .spent, .spending, .funded, .unassigned]

        for (identifier, values) in expected {
            let locale = Locale(identifier: identifier)
            for (state, value) in zip(states, values) {
                #expect(state.statusText(locale: locale, bundle: actualiBundle) == value)
            }
        }
    }

    @Test func quickAssignUsesActualHistoryAndProducesFinalAmounts() {
        let current = makeCategory(budgeted: 10000, spent: -4000, available: 6000)
        let history = [
            makeCategory(budgeted: 9000, spent: -8000, available: 1000),
            makeCategory(budgeted: 6000, spent: -4000, available: 2000),
            makeCategory(budgeted: 3000, spent: 1000, available: 4000),
        ]
        let byKind = Dictionary(uniqueKeysWithValues:
            current.quickAssignSuggestions(history: history).map { ($0.kind, $0.amount) })

        #expect(byKind[.spentLastMonth] == 8000)
        #expect(byKind[.assignedLastMonth] == 9000)
        #expect(byKind[.averageSpent] == 4000)
        #expect(byKind[.resetAvailable] == 4000)
        #expect(byKind[.setToZero] == 0)
    }

    @Test func quickAssignOmitsUnavailableHistoricalChoices() {
        let current = makeCategory(budgeted: 0, spent: 0, available: 0)
        #expect(current.quickAssignSuggestions(history: []).isEmpty)
    }

    /// With one history month the average equals Spent Last Month; offering
    /// both would just duplicate the suggestion.
    @Test func quickAssignOmitsAverageForASingleHistoryMonth() {
        let current = makeCategory(budgeted: 10000, spent: -4000, available: 6000)
        let history = [makeCategory(budgeted: 9000, spent: -8000, available: 1000)]
        let kinds = current.quickAssignSuggestions(history: history).map(\.kind)
        #expect(!kinds.contains(.averageSpent))
        #expect(kinds.contains(.spentLastMonth))
    }

    @Test func filterMatchesTheStatesItNames() {
        let overspent = makeCategory(budgeted: 0, spent: -100, available: -100)
        let unassigned = makeCategory(budgeted: 0, spent: 0, available: 0)
        let funded = makeCategory(budgeted: 100, spent: 0, available: 100)
        let approaching = makeCategory(budgeted: 10000, spent: -8000, available: 2000)

        #expect(BudgetCategoryFilter.all.includes(funded))
        #expect(BudgetCategoryFilter.overspent.includes(overspent))
        #expect(!BudgetCategoryFilter.overspent.includes(unassigned))
        #expect(BudgetCategoryFilter.unassigned.includes(unassigned))
        #expect(BudgetCategoryFilter.onTrack.includes(funded))
        #expect(!BudgetCategoryFilter.onTrack.includes(unassigned))
        #expect(BudgetCategoryFilter.approachingLimit.includes(approaching))
        #expect(!BudgetCategoryFilter.approachingLimit.includes(funded))
        #expect(!BudgetCategoryFilter.approachingLimit.includes(overspent))
    }

    @Test func filterFollowsTheDisplayedAmountWhenDecimalsAreHidden() {
        let overByCents = makeCategory(budgeted: 10000, spent: -10047, available: -47)
        #expect(BudgetCategoryFilter.overspent.includes(overByCents))
        #expect(!BudgetCategoryFilter.overspent.includes(overByCents, hidingDecimalPlaces: true))

        let overByHalf = makeCategory(budgeted: 10000, spent: -10050, available: -50)
        #expect(BudgetCategoryFilter.overspent.includes(overByHalf, hidingDecimalPlaces: true))

        // Shows "0" and "Fully spent", so neither chip for money left may list it.
        let centsLeft = makeCategory(budgeted: 10000, spent: -9953, available: 47)
        for filter in [BudgetCategoryFilter.approachingLimit, .onTrack] {
            #expect(filter.includes(centsLeft))
            #expect(!filter.includes(centsLeft, hidingDecimalPlaces: true))
        }
    }

    @Test(arguments: ["fr_FR", "pt_BR", "it_IT"])
    func filterTitlesSelectTheCorrectPluralBranchForZeroOneAndTwo(identifier: String) {
        let expected = [
            "fr_FR": ["Non financée (0)", "Non financée (1)", "Non financées (2)"],
            "pt_BR": ["Não financiada (0)", "Não financiada (1)", "Não financiadas (2)"],
            "it_IT": ["Non finanziate (0)", "Non finanziata (1)", "Non finanziate (2)"],
        ][identifier]!

        let titles = (0...2).map { count in
            BudgetCategoryFilter.unassigned.title(
                count: count,
                isTrackingBudget: false,
                locale: Locale(identifier: identifier),
                bundle: actualiBundle
            )
        }

        #expect(titles == expected)
    }

    @Test(arguments: ["fr_FR", "es_ES", "pt_BR", "de_DE", "it_IT", "nl_NL"])
    func everyFilterUsesLocalizedLabelsAndAccessibilityWrapper(identifier: String) {
        let locale = Locale(identifier: identifier)
        let wrapper = ReportStrings.text("Show %@ categories", locale: locale, bundle: actualiBundle)
        let englishWrapper = ReportStrings.text("Show %@ categories", locale: Locale(identifier: "en_US"), bundle: actualiBundle)

        #expect(wrapper != englishWrapper)
        for filter in BudgetCategoryFilter.allCases {
            for isTrackingBudget in [false, true] {
                for count in 0...2 {
                    let title = filter.title(
                        count: count,
                        isTrackingBudget: isTrackingBudget,
                        locale: locale,
                        bundle: actualiBundle
                    )
                    #expect(title.contains("\(count)"))
                    #expect(!title.contains("budget.filter."))
                    #expect(title != filter.title(
                        count: count,
                        isTrackingBudget: isTrackingBudget,
                        locale: Locale(identifier: "en_US"),
                        bundle: actualiBundle
                    ))

                    let accessibilityLabel = ReportStrings.format(
                        "Show %@ categories",
                        title,
                        locale: locale,
                        bundle: actualiBundle
                    )
                    #expect(accessibilityLabel == wrapper.replacingOccurrences(of: "%@", with: title))
                }
            }
        }
    }

    /// The toolbar stepper abbreviates the month so its `.principal` item keeps
    /// a width UIKit will still centre; everything that reads a month aloud or
    /// in prose keeps the full name.
    @Test func toolbarMonthTitleAbbreviatesButKeepsTheYear() {
        let short = MonthPicker.shortTitle(for: "2026-09")
        #expect(short.contains("2026"))
        #expect(short.count <= MonthPicker.title(for: "2026-09").count)
        // Unparseable input falls through unchanged, like `title(for:)`.
        #expect(MonthPicker.shortTitle(for: "not-a-month") == "not-a-month")
    }

    @Test func monthKeysShiftAcrossTheYearBoundary() {
        #expect(BudgetStore.shiftBudgetMonth("2026-01", by: -1) == "2025-12")
        #expect(BudgetStore.shiftBudgetMonth("2026-12", by: 1) == "2027-01")
        #expect(BudgetStore.shiftBudgetMonth("2026-06", by: 0) == "2026-06")
        #expect(BudgetStore.shiftBudgetMonth("not-a-month", by: -1) == nil)
    }

    @Test func coverSourcesPrioritizeFullCoverageThenSameGroup() {
        let overspent = makeCategory(id: "target", groupId: "home", budgeted: 0, spent: -5000, available: -5000)
        let partialSameGroup = makeCategory(id: "partial", groupId: "home", budgeted: 3000, spent: 0, available: 3000)
        let largeOtherGroup = makeCategory(id: "large", groupId: "other", budgeted: 12000, spent: 0, available: 12000)
        let smallSameGroup = makeCategory(id: "small", groupId: "home", budgeted: 6000, spent: 0, available: 6000)
        let context = BudgetTransferContext(
            category: overspent,
            budget: BudgetMonth(
                month: overspent.month,
                categoryBudgets: [partialSameGroup, largeOtherGroup, smallSameGroup],
                toBudget: 0
            )
        )

        #expect(context.rankedCategories.map(\.categoryId)
            == ["small", "large", "partial"])
        #expect(!context.canUseToBudget)
    }

    @Test func coverAmountAndLimitFollowTheSelectedSource() {
        let overspent = makeCategory(
            id: "target",
            groupId: "home",
            budgeted: 0,
            spent: -5000,
            available: -5000
        )
        let partial = makeCategory(
            id: "partial",
            groupId: "home",
            budgeted: 1200,
            spent: 0,
            available: 1200
        )
        let sufficient = makeCategory(
            id: "sufficient",
            groupId: "home",
            budgeted: 6000,
            spent: 0,
            available: 6000
        )
        let context = BudgetTransferContext(
            category: overspent,
            budget: BudgetMonth(
                month: overspent.month,
                categoryBudgets: [partial, sufficient],
                toBudget: 3000
            )
        )

        // Selecting a category limits the suggested amount to what it has.
        #expect(context.suggestedCoverAmount(fromCategoryId: "partial") == 1200)
        #expect(context.coverLimit(fromCategoryId: "partial") == 1200)

        // Switching to a sufficiently funded category still caps at the overspend.
        #expect(context.suggestedCoverAmount(fromCategoryId: "sufficient") == 5000)
        #expect(context.coverLimit(fromCategoryId: "sufficient") == 6000)

        // To Budget is limited by its own balance, like upstream, so covering
        // never pushes it negative.
        #expect(context.suggestedCoverAmount(fromCategoryId: nil) == 3000)
        #expect(context.coverLimit(fromCategoryId: nil) == 3000)

        let funded = BudgetTransferContext(
            category: overspent,
            budget: BudgetMonth(month: overspent.month, categoryBudgets: [partial], toBudget: 9000)
        )
        #expect(funded.suggestedCoverAmount(fromCategoryId: nil) == 5000)
        #expect(funded.coverLimit(fromCategoryId: nil) == 9000)
    }

    @Test func aTopUpCoversItsAmountForACategoryStillInTheGreen() {
        let dining = makeCategory(id: "dining", groupId: "home", budgeted: 20000, spent: -18800, available: 1200)
        let spare = makeCategory(id: "spare", groupId: "home", budgeted: 30000, spent: 0, available: 30000)
        let context = BudgetTransferContext(
            category: dining,
            budget: BudgetMonth(month: dining.month, categoryBudgets: [spare], toBudget: 4000),
            topUp: 18853
        )
        // Brings money in, like covering, though the balance is positive.
        #expect(context.amount == -18853)
        #expect(context.canUseToBudget)
        #expect(context.suggestedCoverAmount(fromCategoryId: "spare") == 18853)
        #expect(context.suggestedCoverAmount(fromCategoryId: nil) == 4000)
    }

    @Test func toBudgetTransferUsesCategoriesAsTheOtherEndpoint() {
        let partial = makeCategory(id: "partial", groupId: "home", budgeted: 3000, spent: 0, available: 3000)
        let large = makeCategory(id: "large", groupId: "other", budgeted: 12000, spent: 0, available: 12000)
        let small = makeCategory(id: "small", groupId: "home", budgeted: 6000, spent: 0, available: 6000)
        let context = BudgetTransferContext(toBudgetIn: BudgetMonth(
            month: "2026-07",
            categoryBudgets: [partial, large, small],
            toBudget: -5000
        ))

        #expect(context.amount == -5000)
        #expect(context.rankedCategories.map(\.categoryId) == ["small", "large", "partial"])
        #expect(!context.canUseToBudget)
    }

    /// Actual notes covering and moves out of a category, but not handing out
    /// To Budget's surplus.
    @Test func onlyToBudgetsOwnSurplusGoesUnnoted() {
        func context(available: Int, topUp: Int? = nil) -> BudgetTransferContext {
            let category = makeCategory(id: "cat", groupId: "home", budgeted: 0, spent: 0, available: available)
            return BudgetTransferContext(
                category: category,
                budget: BudgetMonth(month: category.month, categoryBudgets: [category], toBudget: 1000),
                topUp: topUp
            )
        }
        func toBudgetContext(_ toBudget: Int) -> BudgetTransferContext {
            BudgetTransferContext(toBudgetIn: BudgetMonth(month: "2026-07", categoryBudgets: [], toBudget: toBudget))
        }

        #expect(context(available: -5000).notedMove == .cover)
        #expect(context(available: 1200, topUp: 800).notedMove == .cover)
        #expect(context(available: 5000).notedMove == .transfer)
        #expect(toBudgetContext(-5000).notedMove == .cover)
        #expect(toBudgetContext(5000).notedMove == nil)
    }
}
