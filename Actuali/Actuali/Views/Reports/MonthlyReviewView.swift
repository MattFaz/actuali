import SwiftUI

struct MonthlyReviewView: View {
    @EnvironmentObject private var store: BudgetStore
    @Environment(\.locale) private var locale
    @State private var month: String
    @State private var review: MonthlyReview?
    @State private var transactions: [Transaction] = []
    @State private var rowCache = MonthlyReview.RowCache()
    @State private var loaded: Request?
    @State private var loadError: String?

    init(month: String?, currentMonth: String) {
        _month = State(initialValue: min(month ?? currentMonth, currentMonth))
    }

    private struct Request: Hashable {
        let month: String
        let database: ObjectIdentifier?
        let version: Int
        let today: DayDate
        let months: BudgetMonths

        var isFuture: Bool {
            MonthlyReview.isFuture(month, today: today, months: months)
        }
    }

    private var request: Request {
        Request(month: month, database: store.databaseForLogger.map(ObjectIdentifier.init),
                version: store.dataVersion, today: .today(), months: store.budgetMonths)
    }

    private func periodTitle(previous: Bool) -> String {
        let shown = previous ? BudgetMonthMath.prevMonth(month) : month
        let months = store.budgetMonths
        if let end = previous ? review?.priorThrough : review?.through, let start = months.period(shown)?.lowerBound {
            return "\(start.displayText) – \(end.displayText)"
        }
        return months.datesText(shown, locale: locale) ?? MonthPicker.title(for: shown, locale: locale)
    }

    private var previousTitle: String {
        periodTitle(previous: true)
    }

    var body: some View {
        List {
            MonthPicker(selectedMonth: $month, dates: store.budgetMonths.datesText(month, locale: locale))
                .accessibilityIdentifier("monthlyReview.month")
            if store.databaseForLogger == nil {
                ContentUnavailableView("No budget open", systemImage: "chart.bar.xaxis")
            } else if request.isFuture {
                ContentUnavailableView("Choose the current month or an earlier month.", systemImage: "calendar")
                    .accessibilityIdentifier("monthlyReview.future")
            } else if let review, loaded == request {
                if !review.net.current.isEmpty {
                    MonthlyReviewSummary(review: review, month: month, transactions: transactions)
                        .id(request)
                }
                Section {
                    comparison(Text("Income"), review.income, id: "income")
                    comparison(Text("Expenses"), review.expenses, id: "expenses")
                    comparison(Text("Net"), review.net, id: "net")
                } header: {
                    Text("Cash Flow")
                } footer: {
                    if review.through != nil {
                        Text("Month-to-date compared with \(previousTitle). Transfers and off-budget accounts are excluded.")
                    } else if !store.budgetMonths.isCalendar {
                        Text("Changes are relative to \(previousTitle). Transfers and off-budget accounts are excluded.")
                    } else {
                        Text("Changes are relative to \(previousTitle). Figures use calendar months and exclude transfers and off-budget accounts.")
                    }
                }

                if !review.drivers.isEmpty {
                    Section("Changes in net cash flow by category") {
                        ForEach(review.drivers) { driver in
                            comparison(Text(verbatim: driver.name ?? String(localized: "Uncategorized", locale: locale)),
                                       driver.comparison, id: "driver.\(driver.id ?? "none")")
                        }
                    }
                }

                Section("Goal progress") {
                    if review.goals.isEmpty {
                        Text("No goals this month").foregroundStyle(.secondary)
                    }
                    ForEach(review.goals) { category in
                        if let target = category.goal, let difference = category.differenceToGoal {
                            DisclosureGroup {
                                LabeledContent("Goal", value: amount(target))
                                if category.longGoal {
                                    LabeledContent("Balance", value: amount(category.available))
                                } else {
                                    LabeledContent("Budgeted", value: amount(category.budgeted))
                                }
                                LabeledContent("Difference", value: amount(difference))
                            } label: {
                                VStack(alignment: .leading) {
                                    Text(category.categoryName)
                                    Text(verbatim: "\(amount(category.goalTrackedAmount)) / \(amount(target))")
                                        .foregroundStyle(.secondary).monospacedDigit()
                                }
                            }
                            .accessibilityIdentifier("monthlyReview.goal.\(category.categoryId)")
                        }
                    }
                }
            } else if let loadError {
                ContentUnavailableView("Could not load reports", systemImage: "exclamationmark.triangle", description: Text(loadError))
            } else {
                ProgressView()
            }
        }
        .navigationTitle("Monthly review")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .task(id: request) {
            let key = request
            review = nil
            loadError = nil
            guard !key.isFuture, let database = store.databaseForLogger else { return }
            do {
                let categories = try await database.fetchBudgetMonth(month: key.month).categoryBudgets
                try Task.checkCancellation()
                let rows = try await rowCache.transactions(for: database, version: key.version) {
                    try await database.fetchTransactionsForReports()
                }
                let excluded = store.offBudgetAccountIds
                let result = try await ReportComputation.compute(transactions: rows) {
                    MonthlyReview(month: key.month, today: key.today, transactions: $0, offBudgetAccountIds: excluded,
                                  categories: categories, months: key.months)
                }
                guard key == request, !Task.isCancelled else { return }
                transactions = rows
                loaded = key
                review = result
            } catch {
                guard key == request, !Task.isCancelled else { return }
                loadError = error.localizedDescription
            }
        }
    }

    private func amount(_ cents: Int) -> String {
        store.displayBalance(cents, locale: locale)
    }

    private func comparison(_ title: Text, _ figures: MonthlyReview.Comparison, id: String) -> some View {
        DisclosureGroup {
            supportingRows(periodTitle(previous: false), figures.amount, figures.current)
            supportingRows(previousTitle, figures.priorAmount, figures.previous)
        } label: {
            VStack(alignment: .leading) {
                LabeledContent { Text(amount(figures.amount)) } label: { title }
                LabeledContent("Change", value: amount(figures.change))
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            .monospacedDigit()
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("monthlyReview.\(id)")
        }
    }

    @ViewBuilder
    private func supportingRows(_ title: String, _ total: Int, _ rows: [Transaction]) -> some View {
        LabeledContent(title, value: amount(total)).font(.headline)
        if rows.isEmpty {
            Text("No transactions").foregroundStyle(.secondary)
        }
        ForEach(rows) { row in
            TransactionRow(transaction: row, onToggleCleared: nil)
                .accessibilityIdentifier("transactionRow.\(row.id)")
        }
    }
}

private struct MonthlyReviewSummary: View {
    @EnvironmentObject private var store: BudgetStore
    let review: MonthlyReview
    let month: String
    let transactions: [Transaction]
    @State private var summary: String?

    var body: some View {
        AIReviewSection(
            feature: .monthlyReview, header: "AI summary", action: "Generate summary",
            setup: "Set up AI in More → AI Assistant to generate a summary.",
            actionID: "monthlyReview.generate", provided: .init(monthlyTrends: .init(review)),
            report: { access in
                let source = AIReport(currency: store.currencyCode, period: month,
                                      current: review.net.current, previous: review.net.previous)
                return try await store.aiReport(source, access: access, month: month, today: .today(), transactions: transactions)
            },
            prompt: MonthlyReviewAI.prompt, parse: { text, context in try MonthlyReviewAI.summary(text, detailed: !context.report.isEmpty) },
            result: $summary
        ) { summary in
            Text(verbatim: summary)
                .accessibilityIdentifier("monthlyReview.summary")
        }
    }
}
