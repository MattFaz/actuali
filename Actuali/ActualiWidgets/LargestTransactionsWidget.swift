import SwiftUI
import WidgetKit

struct LargestTransactionsEntry: TimelineEntry {
    let date: Date
    /// When true the rows arrive newest first rather than largest first, so
    /// the header stops claiming they're the largest.
    let balancesHidden: Bool
    let transactions: [WidgetTransaction]
    let hasSnapshot: Bool
    /// This month's net spending as a positive amount, like Top Spending's
    /// header, shown above the Large and Extra Large Portrait rows; masked
    /// upstream when balances are hidden. Defaulted so the Small and Medium
    /// entries don't have to spell it out.
    var formattedTotalSpending: String?
    /// The days this month covers; nil for a calendar month.
    var monthDates: WidgetMonthDates?

    static let sample = LargestTransactionsEntry(
        date: .now,
        balancesHidden: false,
        transactions: [
            WidgetTransaction(id: "1", payeeName: "Landlord", categoryName: "🏠 Rent", amount: -145_000, formattedAmount: "-$1,450.00", date: 20_261_101),
            WidgetTransaction(id: "2", payeeName: "Fresh Market", categoryName: "🛒 Groceries", amount: -18342, formattedAmount: "-$183.42", date: 20_261_118),
            WidgetTransaction(id: "3", payeeName: "City Power", categoryName: "💡 Utilities", amount: -9611, formattedAmount: "-$96.11", date: 20_261_109),
        ],
        hasSnapshot: true,
        formattedTotalSpending: "$1,842.00"
    )
}

extension LargestTransactionsEntry {
    /// The list is this month's, so it goes stale when the month rolls over
    /// even without new data; the app's write reloads it sooner.
    static func current(for family: WidgetFamily) -> LargestTransactionsEntry {
        let limit = WidgetRowLimits.largestTransactions.rows(for: family)
        guard let snapshot = WidgetSnapshotStore.standard()?.read(),
              snapshot.isForSpendingMonth(containing: .now) else {
            return LargestTransactionsEntry(date: .now, balancesHidden: false, transactions: [], hasSnapshot: false)
        }
        return LargestTransactionsEntry(
            date: snapshot.generatedAt,
            balancesHidden: snapshot.balancesHidden,
            transactions: snapshot.largestTransactions(limit: limit),
            hasSnapshot: true,
            formattedTotalSpending: snapshot.spendingMonthDates == nil ? snapshot.formattedTotalSpending : snapshot.formattedSpendingMonthTotal,
            monthDates: snapshot.spendingMonthDates ?? snapshot.monthDates
        )
    }
}

struct LargestTransactionsWidgetView: View {
    @Environment(\.widgetFamily) private var family
    @Environment(\.locale) private var locale

    let entry: LargestTransactionsEntry

    var body: some View {
        Group {
            if let largest = entry.transactions.first {
                if family == .systemSmall {
                    smallLayout(largest)
                } else {
                    listLayout
                }
            } else {
                emptyState
            }
        }
        .containerBackground(.fill.tertiary, for: .widget)
        .widgetURL(URL(string: "actuali://accounts"))
    }

    private var emptyState: some View {
        VStack(spacing: 4) {
            Image(systemName: "arrow.up.right.circle")
                .font(.title3)
                .foregroundStyle(.secondary)
            Text(entry.hasSnapshot
                ? String(localized: "No spending this month yet")
                : String(localized: "Open Actuali to load your budget"))
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
    }

    private func smallLayout(_ transaction: WidgetTransaction) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            header
            Spacer(minLength: 0)
            VStack(alignment: .leading, spacing: 2) {
                Text(transaction.formattedAmount)
                    .foregroundStyle(transaction.amountColor(hidden: entry.balancesHidden))
                    .font(.title2.weight(.semibold))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                Text(transaction.payeeName ?? "")
                    .font(.caption.weight(.medium))
                    .lineLimit(1)
                Text(transaction.detail(locale: locale))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("largestTransactionsWidget.transactionRow")
            Spacer(minLength: 0)
            WidgetUpdatedFooter(date: entry.date)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    /// Medium's three rows, or on Large and Extra Large Portrait the month's
    /// total and then as many rows as fit. The largest wins when the
    /// height runs out.
    private var listLayout: some View {
        VStack(alignment: .leading, spacing: 6) {
            header
            if family.isLarge, let total = entry.formattedTotalSpending {
                totalSpentHeader(total)
            }
            WidgetFittedRows(items: entry.transactions) { transaction in
                WidgetDatedRow(
                    title: transaction.payeeName ?? "",
                    categoryLabels: transaction.categoryLabels,
                    date: transaction.formattedDate(locale: locale),
                    amount: transaction.formattedAmount,
                    amountColor: transaction.amountColor(hidden: entry.balancesHidden)
                )
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("largestTransactionsWidget.transactionRow")
            }
            Spacer(minLength: 0)
            WidgetUpdatedFooter(date: entry.date)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    /// A row like To Be Budgeted's summary, since the widget's own header
    /// already sits above it. Black and unsigned, like Monthly Spending
    /// under budget.
    private func totalSpentHeader(_ total: String) -> some View {
        HStack {
            Text(entry.monthDates.map { WidgetDateFormatting.dates($0, locale: locale) } ?? String(localized: "Monthly Spending"))
                .font(.subheadline)
                .lineLimit(1)
            Spacer(minLength: 8)
            Text(total)
                .font(.subheadline.weight(.semibold))
                .monospacedDigit()
                .lineLimit(1)
                .fixedSize()
        }
        .padding(.bottom, 4)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("largestTransactionsWidget.totalSpent")
    }

    /// Hidden balances order by date, so the header says so rather than
    /// calling the newest purchases the largest. Small takes a shorter
    /// title: the full one truncates there at the default text size.
    private var header: some View {
        WidgetHeader(
            title: entry.balancesHidden ? String(localized: "Recent Spending")
                : family == .systemSmall ? String(localized: "Largest") : String(localized: "Largest Transactions"),
            icon: "arrow.up.right.circle"
        )
    }
}
