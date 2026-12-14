import SwiftUI

struct MonthlyReviewView: View {
    @EnvironmentObject private var store: BudgetStore
    @Environment(\.locale) private var locale
    @State private var month: String
    @State private var review: MonthlyReview?
    @State private var rowCache = MonthlyReview.RowCache()
    @State private var loaded: Request?
    @State private var loadError: String?

    init(month: String) {
        _month = State(initialValue: min(month, BudgetMonthMath.currentMonth()))
    }

    private struct Request: Hashable {
        let month: String
        let database: ObjectIdentifier?
        let version: Int
        let today: DayDate

        var isFuture: Bool {
            MonthlyReview.isFuture(month, today: today)
        }
    }

    private var request: Request {
        Request(month: month, database: store.databaseForLogger.map(ObjectIdentifier.init),
                version: store.dataVersion, today: .today())
    }

    private func periodTitle(previous: Bool) -> String {
        if let today = review?.through {
            let end = previous ? today.adding(months: -1) : today
            let start = DayDate(year: end.year, month: end.month, day: 1)
            return "\(start.displayText) – \(end.displayText)"
        }
        return MonthPicker.title(for: previous ? BudgetMonthMath.prevMonth(month) : month, locale: locale)
    }

    private var previousTitle: String {
        periodTitle(previous: true)
    }

    var body: some View {
        List {
            MonthPicker(selectedMonth: $month)
                .accessibilityIdentifier("monthlyReview.month")
            if store.databaseForLogger == nil {
                ContentUnavailableView("No budget open", systemImage: "chart.bar.xaxis")
            } else if request.isFuture {
                ContentUnavailableView("Choose the current month or an earlier month.", systemImage: "calendar")
                    .accessibilityIdentifier("monthlyReview.future")
            } else if let review, loaded == request {
                if !review.net.current.isEmpty {
                    MonthlyReviewSummary(review: review)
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
                    MonthlyReview(month: key.month, today: key.today, transactions: $0, offBudgetAccountIds: excluded, categories: categories)
                }
                guard key == request, !Task.isCancelled else { return }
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
    @Environment(\.locale) private var locale
    let review: MonthlyReview
    @State private var provider: LLMProvider?
    @State private var confirming = false
    @State private var generating = false
    @State private var summary: String?
    @State private var failure: String?

    private let feature = AIFeature.monthlyReview
    private var name: String {
        provider?.displayName ?? ""
    }

    var body: some View {
        Section {
            if let summary {
                Text(verbatim: summary)
                    .accessibilityIdentifier("monthlyReview.summary")
            } else if generating {
                ProgressView()
            } else if let provider {
                Button {
                    if provider.isOnDevice {
                        generating = true
                    } else {
                        confirming = true
                    }
                } label: {
                    Label("Generate summary", systemImage: "sparkles")
                }
                .accessibilityIdentifier("monthlyReview.generate")
                .alert(String(localized: "Send to \(name)"), isPresented: $confirming) {
                    Button("Cancel", role: .cancel) {}
                    Button("Send") {
                        guard LLMSettings().provider == provider else { return }
                        LLMSettings().recordConsent(to: provider)
                        generating = true
                    }
                } message: {
                    Text(verbatim: feature.note + "\n\n" + String(localized: "\(name)'s own privacy policy applies to what it receives."))
                }
                if let failure {
                    Text(verbatim: failure).foregroundStyle(.red)
                }
            } else {
                Text("Set up AI in More → AI Assistant to generate a summary.")
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("AI summary")
        } footer: {
            if provider != nil {
                Text(verbatim: name + " · " + feature.note)
            }
        }
        .onAppear {
            let settings = LLMSettings()
            if !generating, summary == nil {
                provider = settings.isConfigured ? settings.provider : nil
            }
        }
        .task(id: generating) {
            guard generating, let provider else { return }
            defer { generating = false }
            failure = nil
            let settings = LLMSettings()
            do {
                guard settings.provider == provider, settings.hasConsented(to: provider) else { throw LLMError.invalidResponse }
                let context = AIContext(access: settings.access(for: feature, provider: provider),
                                        provided: .init(monthlyTrends: .init(review)), budget: store)
                let client = try settings.makeClient(for: feature, provider: provider)
                try Task.checkCancellation()
                let reply = try await client.complete(MonthlyReviewAI.prompt(context, locale: locale))
                LLMUsageLog(feature: feature, provider: provider).record(reply.usage, uses: 1)
                guard !Task.isCancelled, settings.provider == provider else { return }
                summary = try MonthlyReviewAI.summary(reply.text)
            } catch {
                if !Task.isCancelled {
                    failure = error.localizedDescription
                }
            }
        }
    }
}
