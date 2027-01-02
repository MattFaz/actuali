import SwiftUI
import Testing
import UIKit
@testable import Actuali

struct CompactBudgetPresentationTests {
    private var actualiBundle: Bundle {
        Bundle(identifier: "com.mfazz.ActualiOS")!
    }

    @Test @MainActor func groupHeaderHeightDoesNotDependOnTotalsVisibility() throws {
        let store = BudgetStore.previewInstance()
        let totals = CategoryGroupTotals([
            category(budgeted: 50000, spent: -31500, available: 18500),
        ])

        for showsSpent in [false, true] {
            let visibleHeader = CompactBudgetGroupHeader(
                name: "Emergency Savings",
                isCollapsed: false,
                onSetHidden: { _ in },
                totals: totals,
                showsSpent: showsSpent,
                showsBudgeted: true,
                onToggleCollapse: {}
            )
            .environmentObject(store)
            .frame(width: 390)
            let hiddenHeader = CompactBudgetGroupHeader(
                name: "Emergency Savings",
                isCollapsed: false,
                onSetHidden: { _ in },
                totals: nil,
                showsSpent: showsSpent,
                showsBudgeted: true,
                onToggleCollapse: {}
            )
            .environmentObject(store)
            .frame(width: 390)

            #expect(try renderedHeight(visibleHeader) == renderedHeight(hiddenHeader))
        }
    }

    @Test func envelopeOverviewUsesToBudgetAndHidesSpentWithoutAPlaceholder() {
        let budget = BudgetMonth(
            month: "2026-08",
            categoryBudgets: [
                category(budgeted: 50000, spent: -31500, available: 18500),
            ],
            toBudget: 12500
        )

        let overview = CompactBudgetOverview(
            budget: budget,
            showsSpent: false,
            currentMonth: "2026-08"
        )

        #expect(overview.leading == .init(kind: .toBudget, amount: 12500))
        #expect(overview.columns == [
            .init(kind: .budgeted, amount: 50000),
            .init(kind: .balance, amount: 18500),
        ])
        #expect(CompactBudgetTableLayout(isTrackingBudget: false, showsSpent: false).expenseColumns == [
            .budgeted,
            .balance,
        ])
        #expect(CompactBudgetTableLayout(isTrackingBudget: false, showsSpent: false).incomeColumns == [
            nil,
            .received,
        ])
    }

    @Test func groupHeaderPresentationOmitsEveryTotalWhenDisabled() {
        let totals = CategoryGroupTotals([
            category(budgeted: 50000, spent: -31500, available: 18500),
        ])

        #expect(CompactBudgetGroupHeaderPresentation(totals: nil, showsSpent: true).columns.isEmpty)
        #expect(CompactBudgetGroupHeaderPresentation(totals: totals, showsSpent: false).columns == [
            .init(type: .budgeted, amount: 50000),
            .init(type: .balance, amount: 18500),
        ])
        #expect(CompactBudgetGroupHeaderPresentation(totals: totals, showsSpent: true).columns == [
            .init(type: .budgeted, amount: 50000),
            .init(type: .spent, amount: -31500),
            .init(type: .balance, amount: 18500),
        ])
    }

    /// GH #562: hiding budgeted amounts drops the Budgeted column everywhere,
    /// income included, so income columns stay aligned with expense rows.
    @Test func hidingBudgetedDropsTheColumnFromLayoutOverviewAndGroupTotals() {
        #expect(CompactBudgetTableLayout(isTrackingBudget: true, showsSpent: true, showsBudgeted: false).expenseColumns == [
            .spent,
            .balance,
        ])
        #expect(CompactBudgetTableLayout(isTrackingBudget: true, showsSpent: true, showsBudgeted: false).incomeColumns == [
            nil,
            .received,
        ])
        #expect(CompactBudgetTableLayout(isTrackingBudget: true, showsSpent: false, showsBudgeted: false).incomeColumns == [
            .received,
        ])

        let totals = CategoryGroupTotals([
            category(budgeted: 50000, spent: -31500, available: 18500),
        ])
        #expect(CompactBudgetGroupHeaderPresentation(totals: totals, showsSpent: false, showsBudgeted: false).columns == [
            .init(type: .balance, amount: 18500),
        ])

        let budget = BudgetMonth(
            month: "2026-08",
            categoryBudgets: [
                category(budgeted: 50000, spent: -31500, available: 18500),
            ],
            toBudget: 12500
        )
        let overview = CompactBudgetOverview(
            budget: budget,
            showsSpent: true,
            showsBudgeted: false,
            currentMonth: "2026-08"
        )
        #expect(overview.leading == .init(kind: .toBudget, amount: 12500))
        #expect(overview.columns == [
            .init(kind: .spent, amount: -31500),
            .init(kind: .balance, amount: 18500),
        ])
    }

    /// GH #562: the Clean summary drops the Budgeted cell but keeps both rows,
    /// so the card changes content, not height, when the preference goes off.
    @Test @MainActor func cleanSummaryKeepsBothRowsWithoutBudgeted() throws {
        let budget = BudgetMonth(
            month: "2026-08",
            categoryBudgets: [
                category(budgeted: 50000, spent: -31500, available: 18500),
            ],
            toBudget: 12500
        )
        let store = BudgetStore.previewInstance()

        let images = try [true, false].map { showsBudgeted in
            try renderedImage(
                CleanBudgetSummary(budget: budget, showsBudgeted: showsBudgeted)
                    .environmentObject(store)
                    .frame(width: 390)
            )
        }

        #expect(images[0].height == images[1].height)
        // Same height alone would pass if the flag were ignored; the pixels
        // must differ too.
        #expect(images[0].dataProvider?.data as Data? != images[1].dataProvider?.data as Data?)
    }

    @Test func groupHeaderAccessibilityOmitsHiddenAmounts() {
        let locale = Locale(identifier: "fr_FR")
        #expect(CompactBudgetAccessibility.groupHeader(
            name: "Courses",
            state: "développé",
            budgeted: nil,
            spent: nil,
            balance: "5,00 €",
            locale: locale,
            bundle: actualiBundle
        ) == "Courses, développé, solde 5,00 €")
        #expect(CompactBudgetAccessibility.groupHeader(
            name: "Courses",
            state: "développé",
            budgeted: nil,
            spent: "3,00 €",
            balance: "5,00 €",
            locale: locale,
            bundle: actualiBundle
        ) == "Courses, développé, dépensé 3,00 €, solde 5,00 €")
        #expect(CompactBudgetAccessibility.groupHeader(
            name: "Courses",
            state: "développé",
            budgeted: "8,00 €",
            spent: "3,00 €",
            balance: "5,00 €",
            locale: locale,
            bundle: actualiBundle
        ) == "Courses, développé, budgété 8,00 €, dépensé 3,00 €, solde 5,00 €")
    }

    @Test func trackingOverviewUsesIncomeAndProjectedSavingsForCurrentMonth() {
        let budget = BudgetMonth(
            month: "2026-08",
            categoryBudgets: [
                category(budgeted: 80000, spent: -60000, available: 20000),
            ],
            incomeCategories: [
                income(budgeted: 125_000, received: 110_000),
            ],
            toBudget: nil
        )

        let overview = CompactBudgetOverview(
            budget: budget,
            showsSpent: true,
            currentMonth: "2026-08"
        )

        #expect(overview.leading == .init(kind: .income, amount: 110_000))
        #expect(overview.columns == [
            .init(kind: .budgeted, amount: 80000),
            .init(kind: .spent, amount: -60000),
            .init(kind: .projected, amount: 45000),
        ])
        #expect(CompactBudgetTableLayout(isTrackingBudget: true, showsSpent: true).incomeColumns == [
            .budgeted,
            nil,
            .received,
        ])
    }

    @Test func pastTrackingOverviewUsesActualSavedAmount() {
        let budget = BudgetMonth(
            month: "2026-07",
            categoryBudgets: [
                category(budgeted: 80000, spent: -60000, available: 20000),
            ],
            incomeCategories: [
                income(budgeted: 125_000, received: 110_000),
            ],
            toBudget: nil
        )

        let overview = CompactBudgetOverview(
            budget: budget,
            showsSpent: false,
            currentMonth: "2026-08"
        )

        #expect(overview.columns.last == .init(kind: .saved, amount: 50000))
    }

    @Test func excludedCategoriesDropOutOfSpentAndSaved() {
        let budget = BudgetMonth(
            month: "2026-07",
            categoryBudgets: [
                category(id: "groceries", budgeted: 80000, spent: -60000, available: 20000),
                category(id: "investments", budgeted: 30000, spent: -30000, available: 0),
            ],
            incomeCategories: [
                income(budgeted: 125_000, received: 110_000),
            ],
            toBudget: nil
        )

        let overview = CompactBudgetOverview(
            budget: budget,
            showsSpent: true,
            excludedFromSpentCategoryIds: ["investments"],
            currentMonth: "2026-08"
        )

        #expect(overview.columns == [
            .init(kind: .budgeted, amount: 110_000),
            .init(kind: .spent, amount: -60000),
            .init(kind: .saved, amount: 50000),
        ])
    }

    @Test func balanceToneDistinguishesEverySemanticStateAndPrivacyMasking() {
        #expect(CompactBalanceTone(amount: -1, isMasked: false) == .negative)
        #expect(CompactBalanceTone(amount: 0, isMasked: false) == .zero)
        #expect(CompactBalanceTone(amount: 1, isMasked: false) == .positive)
        #expect(CompactBalanceTone(amount: -1, isMasked: true) == .masked)
        #expect(CompactBalanceTone(amount: 0, isMasked: true) == .masked)
        #expect(CompactBalanceTone(amount: 1, isMasked: true) == .masked)
    }

    @Test func compactDisplayLabelsLocalizeWithoutChangingStableIdentities() {
        let columnIdentities: [(CompactBudgetColumn, String)] = [
            (.budgeted, "Budgeted"), (.spent, "Spent"), (.balance, "Balance"), (.received, "Received"),
        ]
        let statIdentities: [(CompactBudgetOverview.Stat.Kind, String)] = [
            (.toBudget, "toBudget"), (.income, "income"), (.budgeted, "budgeted"),
            (.spent, "spent"), (.saved, "saved"), (.projected, "projected"), (.balance, "balance"),
        ]
        for (column, rawValue) in columnIdentities {
            #expect(column.rawValue == rawValue)
        }
        for (kind, rawValue) in statIdentities {
            #expect(kind.rawValue == rawValue)
        }

        let columns: [(CompactBudgetColumn, [String])] = [
            (.budgeted, ["Budgeted", "Budgété", "Presupuestado", "Orçado", "Budgetiert", "Budgetizzato", "Begroot"]),
            (.spent, ["Spent", "Dépensé", "Gastado", "Gasto", "Ausgegeben", "Speso", "Besteed"]),
            (.balance, ["Balance", "Solde", "Saldo", "Saldo", "Saldo", "Saldo", "Saldo"]),
            (.received, ["Received", "Reçu", "Recibido", "Recebido", "Erhalten", "Ricevuto", "Ontvangen"]),
        ]
        let stats: [(CompactBudgetOverview.Stat.Kind, [String])] = [
            (.toBudget, ["To Budget", "À budgéter", "Por presupuestar", "A orçar", "Zu budgetieren", "Da assegnare", "Te budgetteren"]),
            (.income, ["Income", "Revenus", "Ingresos", "Receitas", "Einkommen", "Reddito", "Inkomen"]),
            (.budgeted, ["Budgeted", "Budgété", "Presupuestado", "Orçado", "Budgetiert", "Budgetizzato", "Begroot"]),
            (.spent, ["Spent", "Dépensé", "Gastado", "Gasto", "Ausgegeben", "Speso", "Besteed"]),
            (.saved, ["Saved", "Enregistré", "Guardado", "Salvo", "Gespeichert", "Salvato", "Opgeslagen"]),
            (.projected, ["Projected", "Prévisionnel", "Previsto", "Projetado", "Prognose", "Previsto", "Verwacht"]),
            (.balance, ["Balance", "Solde", "Saldo", "Saldo", "Saldo", "Saldo", "Saldo"]),
        ]
        let locales = ["en_US", "fr_FR", "es_ES", "pt_BR", "de_DE", "it_IT", "nl_NL"]

        for (index, identifier) in locales.enumerated() {
            let locale = Locale(identifier: identifier)
            for (column, values) in columns {
                #expect(column.label(locale: locale, bundle: actualiBundle) == values[index])
            }
            for (kind, values) in stats {
                #expect(CompactBudgetOverview.Stat(kind: kind, amount: 0)
                    .label(locale: locale, bundle: actualiBundle) == values[index])
            }
        }
    }

    @Test func compactAccessibilityHelpersKeepCompleteArgumentShapes() {
        let locale = Locale(identifier: "fr_FR")
        #expect(CompactBudgetAccessibility.editBudget(
            category: "Courses",
            amount: "10,00 €",
            locale: locale,
            bundle: actualiBundle
        ) == "Modifier le montant prévu pour Courses, 10,00 € prévu")
        #expect(CompactBudgetAccessibility.monthTransactions(
            category: "Courses",
            month: "août 2026",
            amountLabel: "dépensé",
            amount: "5,00 €",
            locale: locale,
            bundle: actualiBundle
        ) == "Transactions de Courses en août 2026 dépensé 5,00 €")
        #expect(CompactBudgetAccessibility.details(
            category: "Courses",
            status: "Financé",
            locale: locale,
            bundle: actualiBundle
        ) == "Détails pour Courses, Financé")
    }

    @Test @MainActor func balanceColorUsesGoalStateWhenEnabled() {
        var underfunded = category(budgeted: 5000, spent: 0, available: 5000)
        underfunded.goal = 10000

        #expect(balanceColor(underfunded, goalsEnabled: true, isMasked: false, statusColor: \.tint) == CategoryProgressState.goalInProgress.tint)
        #expect(balanceColor(underfunded, goalsEnabled: false, isMasked: false, statusColor: \.tint) == CategoryProgressState.funded.tint)
    }

    /// GH #909: exactly zero is gray in both styles, like the web's
    /// makeAmountGrey, while a goal still decides the color when templates
    /// are on — a funded goal stays green at zero, as on the web.
    @Test func balanceColorGraysAZeroBalance() {
        let empty = category(budgeted: 5000, spent: -5000, available: 0)
        #expect(balanceColor(empty, goalsEnabled: false, isMasked: false, statusColor: \.tint) == .secondary)
        #expect(balanceColor(empty, goalsEnabled: true, isMasked: false, statusColor: \.tint) == .secondary)
        #expect(balanceColor(category(budgeted: 5000, spent: -4000, available: 1000), goalsEnabled: false, isMasked: false, statusColor: \.tint) == CategoryProgressState.spending.tint)
        #expect(balanceColor(category(budgeted: 5000, spent: -6000, available: -1000), goalsEnabled: false, isMasked: false, statusColor: \.tint) == CategoryProgressState.overspent.tint)
        let slightlyOverspent = category(budgeted: 5000, spent: -5047, available: -47)
        #expect(balanceColor(
            slightlyOverspent,
            goalsEnabled: false,
            isMasked: false,
            hideDecimalPlaces: true,
            statusColor: \.tint
        ) == .secondary)
        #expect(balanceColor(
            slightlyOverspent,
            goalsEnabled: false,
            isMasked: false,
            hideDecimalPlaces: false,
            statusColor: \.tint
        ) == CategoryProgressState.overspent.tint)

        var funded = empty
        funded.goal = 5000
        #expect(balanceColor(funded, goalsEnabled: true, isMasked: false, statusColor: \.tint) == CategoryProgressState.goalReached.tint)
        #expect(balanceColor(funded, goalsEnabled: false, isMasked: false, statusColor: \.tint) == .secondary)
    }

    /// Hide Balances keeps the Available amount and the rollover arrow
    /// neutral in both styles, so the color can't reveal what the mask hides.
    @Test func balanceColorStaysNeutralWhenMasked() {
        var funded = category(budgeted: 5000, spent: -5000, available: 0)
        funded.goal = 5000
        var underfunded = category(budgeted: 5000, spent: 0, available: 5000)
        underfunded.goal = 10000
        let plain = [-1000, 0, 1000].map { category(budgeted: 5000, spent: $0 - 5000, available: $0) }
        for row in plain + [funded, underfunded] {
            #expect(balanceColor(row, goalsEnabled: true, isMasked: true, statusColor: \.tint) == .primary)
        }
    }

    // MARK: - Rounded cards that fuse where a header docks against the summary

    @Test @MainActor func trackerDocksOnlyAHeaderAtTheSummaryBottom() {
        let tracker = CompactDockTracker()
        tracker.setHeaderTop(140, for: "a")
        #expect(tracker.dockedID == nil) // summary bottom unknown yet

        tracker.setSummaryBottom(140)
        #expect(tracker.dockedID == "a") // flush

        tracker.setHeaderTop(138, for: "a")
        #expect(tracker.dockedID == "a") // small overlap

        tracker.setHeaderTop(146, for: "a")
        #expect(tracker.dockedID == "a") // native List hosting inset

        tracker.setHeaderTop(160, for: "a")
        #expect(tracker.dockedID == nil) // real gap

        tracker.setHeaderTop(110, for: "a")
        #expect(tracker.dockedID == nil) // well under the summary

        tracker.setHeaderTop(100, for: "a")
        tracker.setHeaderTop(142, for: "b")
        #expect(tracker.dockedID == "b") // closest one wins

        tracker.setSummaryBottom(100)
        #expect(tracker.dockedID == "a") // the summary edge moved

        tracker.removeHeader("a")
        #expect(tracker.dockedID == nil) // header left the tree
    }

    @Test func cardShapeSquaresOnlyTheEdgeThatDocks() {
        let radius = CompactBudgetCard.cornerRadius

        let header = CompactBudgetCard.shape(topSquare: true).cornerRadii
        #expect([header.topLeading, header.topTrailing] == [0, 0])
        #expect([header.bottomLeading, header.bottomTrailing] == [radius, radius])

        let summary = CompactBudgetCard.shape(bottomSquare: true).cornerRadii
        #expect([summary.bottomLeading, summary.bottomTrailing] == [0, 0])
        #expect([summary.topLeading, summary.topTrailing] == [radius, radius])

        let apart = CompactBudgetCard.shape().cornerRadii
        #expect([apart.topLeading, apart.topTrailing, apart.bottomLeading, apart.bottomTrailing]
            == [radius, radius, radius, radius])
    }

    @Test func compactRowsAreWhiteInLightMode() {
        let traits = UITraitCollection(userInterfaceStyle: .light)
        #expect(CompactBudgetCard.fill.resolvedColor(with: traits) == UIColor.white)
    }

    @Test func rowsStandOutFromTheGroupHeadersInBothAppearances() {
        for style in [UIUserInterfaceStyle.light, .dark] {
            let traits = UITraitCollection(userInterfaceStyle: style)
            #expect(
                CompactBudgetCard.fill.resolvedColor(with: traits)
                    != CompactBudgetCard.headerFill.resolvedColor(with: traits)
            )
        }
    }

    @Test func uncategorizedBannerStandsOutFromThePageInBothAppearances() {
        for style in [UIUserInterfaceStyle.light, .dark] {
            let traits = UITraitCollection(userInterfaceStyle: style)
            #expect(
                BudgetView.uncategorizedFill.resolvedColor(with: traits)
                    != UIColor.systemGroupedBackground.resolvedColor(with: traits)
            )
        }
    }

    @Test @MainActor func amountKeepsNaturalHeightInShortRows() throws {
        let renderer = ImageRenderer(content: CompactAmountText(amount: 1234)
            .environmentObject(BudgetStore.previewInstance()))
        let natural = try #require(renderer.uiImage)
        renderer.proposedSize = ProposedViewSize(width: 90, height: 8)
        let short = try #require(renderer.uiImage)
        #expect(short.size.height == natural.size.height)
    }

    @Test(arguments: [GoalBadge.Glyph.symbol("target"), .ring(0.5)]) @MainActor func longGoalBalanceStaysInsideItsColumn(glyph: GoalBadge.Glyph) throws {
        let badge = GoalBadge(glyph: glyph, label: "Has a target")
        let renderer = ImageRenderer(content: CompactAmountText(amount: -12_345_678_901, isBalance: true, badge: badge)
            .environmentObject(BudgetStore.previewInstance())
            .dynamicTypeSize(.xxxLarge))
        let fullSize = try #require(renderer.uiImage)
        renderer.proposedSize = ProposedViewSize(width: 60, height: nil)
        let image = try #require(renderer.uiImage)
        #expect(image.size.width <= 60)
        #expect(image.size.height < fullSize.size.height)
    }

    /// Fusing squares corners, never the card's size. The corners themselves are
    /// asserted in `cardShapeSquaresOnlyTheEdgeThatDocks`; a pixel diff of the
    /// header isn't reliable under `ImageRenderer`.
    @Test @MainActor func dockedHeaderKeepsItsHeight() throws {
        let store = BudgetStore.previewInstance()
        let totals = CategoryGroupTotals([
            category(budgeted: 50000, spent: -31500, available: 18500),
        ])

        let images = try [false, true].map { isConnected in
            try renderedImage(
                CompactBudgetGroupHeader(
                    name: "Emergency Savings",
                    isCollapsed: false,
                    totals: totals,
                    showsSpent: true,
                    showsBudgeted: true,
                    onToggleCollapse: {},
                    isConnectedToSummary: isConnected
                )
                .environmentObject(store)
                .frame(width: 390)
            )
        }

        #expect(images[0].height == images[1].height)
    }

    @Test @MainActor func summaryKeepsItsHeightWhenAHeaderDocks() throws {
        let store = BudgetStore.previewInstance()
        let budget = BudgetMonth(
            month: "2026-08",
            categoryBudgets: [
                category(budgeted: 50000, spent: -31500, available: 18500),
            ],
            toBudget: 12500
        )

        let images = try [false, true].map { isConnected in
            try renderedImage(
                CompactBudgetSummary(
                    budget: budget,
                    showsSpent: true,
                    showsBudgeted: true,
                    isHeaderDocked: isConnected
                )
                .environmentObject(store)
                .frame(width: 390)
            )
        }

        #expect(images[0].height == images[1].height)
        #expect(images[0].dataProvider?.data as Data? != images[1].dataProvider?.data as Data?)
    }

    private func category(id: String = "category", budgeted: Int, spent: Int, available: Int) -> CategoryBudget {
        CategoryBudget(
            month: "2026-08",
            categoryId: id,
            categoryName: "Groceries",
            groupId: "group",
            groupName: "Essentials",
            groupSortOrder: 1,
            categorySortOrder: 1,
            budgeted: budgeted,
            spent: spent,
            available: available,
            carryover: 0
        )
    }

    private func income(budgeted: Int, received: Int) -> IncomeCategory {
        IncomeCategory(
            month: "2026-08",
            categoryId: "income",
            categoryName: "Salary",
            groupName: "Income",
            sortOrder: 1,
            budgeted: budgeted,
            received: received
        )
    }

    @MainActor
    private func renderedHeight(_ view: some View) throws -> Int {
        try renderedImage(view).height
    }

    @MainActor
    private func renderedImage(_ view: some View) throws -> CGImage {
        let renderer = ImageRenderer(content: view)
        renderer.scale = 1
        return try #require(renderer.uiImage?.cgImage)
    }
}
