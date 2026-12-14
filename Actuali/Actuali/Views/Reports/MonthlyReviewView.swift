import SwiftUI

struct MonthlyReviewView: View {
    @EnvironmentObject private var store: BudgetStore
    @Environment(\.locale) private var locale
    @State private var month: String
    @State private var review: MonthlyReview?
    @State private var loadError: String?

    init(month: String) {
        _month = State(initialValue: month)
    }

    private struct Request: Equatable {
        let month: String
        let database: ObjectIdentifier?
        let version: Int
    }

    private var request: Request {
        Request(month: month, database: store.databaseForLogger.map(ObjectIdentifier.init), version: store.dataVersion)
    }

    private var previousTitle: String {
        MonthPicker.title(for: BudgetMonthMath.prevMonth(month), locale: locale)
    }

    var body: some View {
        List {
            MonthPicker(selectedMonth: $month)
                .accessibilityIdentifier("monthlyReview.month")
            if store.databaseForLogger == nil {
                ContentUnavailableView("No budget open", systemImage: "chart.bar.xaxis")
            } else if let review {
                Section {
                    comparison(Text("Income"), review.income, id: "income")
                    comparison(Text("Expenses"), review.expenses, id: "expenses")
                    comparison(Text("Net"), review.net, id: "net")
                } header: {
                    Text("Cash Flow")
                } footer: {
                    Text("Changes are relative to \(previousTitle). Figures use calendar months and exclude transfers and off-budget accounts.")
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
            guard let database = store.databaseForLogger else { return }
            do {
                let categories = try await database.fetchBudgetMonth(month: key.month).categoryBudgets
                let rows = try await database.fetchTransactionsForReports()
                let excluded = store.offBudgetAccountIds
                let result = try await ReportComputation.compute(transactions: rows) {
                    MonthlyReview(month: key.month, transactions: $0, offBudgetAccountIds: excluded, categories: categories)
                }
                guard key == request, !Task.isCancelled else { return }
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
            supportingRows(MonthPicker.title(for: month, locale: locale), figures.amount, figures.current)
            supportingRows(previousTitle, figures.priorAmount, figures.previous)
        } label: {
            VStack(alignment: .leading) {
                LabeledContent { Text(amount(figures.amount)) } label: { title }
                LabeledContent("Change", value: amount(figures.change))
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            .monospacedDigit()
        }
        .accessibilityIdentifier("monthlyReview.\(id)")
    }

    @ViewBuilder
    private func supportingRows(_ title: String, _ total: Int, _ rows: [Transaction]) -> some View {
        LabeledContent(title, value: amount(total)).font(.headline)
        if rows.isEmpty {
            Text("No transactions").foregroundStyle(.secondary)
        }
        ForEach(rows) { row in
            TransactionRow(transaction: row, onToggleCleared: nil)
        }
    }
}
