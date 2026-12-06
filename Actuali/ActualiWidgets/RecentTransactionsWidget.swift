import SwiftUI
import WidgetKit

struct RecentTransactionsWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(
            kind: "RecentTransactionsWidget",
            provider: RecentTransactionsProvider()
        ) { entry in
            RecentTransactionsWidgetView(entry: entry)
        }
        .configurationDisplayName(String(localized: "Recent Transactions"))
        .description(String(localized: "Your latest transactions across all accounts."))
        .supportedFamilies(WidgetFamily.systemFamilies())
    }
}

struct RecentTransactionsEntry: TimelineEntry {
    let date: Date
    let balancesHidden: Bool
    let transactions: [WidgetTransaction]
    let hasSnapshot: Bool

    static let sample = RecentTransactionsEntry(
        date: .now,
        balancesHidden: false,
        transactions: [
            WidgetTransaction(id: "1", payeeName: "Corner Café", categoryName: "🍽️ Dining Out", amount: -1250, formattedAmount: "-$12.50", date: 20_261_124),
            WidgetTransaction(id: "2", payeeName: "Fresh Market", categoryName: "🛒 Groceries", amount: -6342, formattedAmount: "-$63.42", date: 20_261_123),
            WidgetTransaction(id: "3", payeeName: "Employer", categoryName: "💰 Income", amount: 245_000, formattedAmount: "$2,450.00", date: 20_261_121),
        ],
        hasSnapshot: true
    )
}

struct RecentTransactionsProvider: TimelineProvider {
    func placeholder(in context: Context) -> RecentTransactionsEntry {
        .sample
    }

    func getSnapshot(in context: Context, completion: @escaping (RecentTransactionsEntry) -> Void) {
        completion(context.isPreview ? .sample : currentEntry(for: context.family))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<RecentTransactionsEntry>) -> Void) {
        let nextMidnight = Calendar.current.startOfDay(for: .now.addingTimeInterval(86400))
        completion(Timeline(entries: [currentEntry(for: context.family)], policy: .after(nextMidnight)))
    }

    private func currentEntry(for family: WidgetFamily) -> RecentTransactionsEntry {
        let limit = WidgetRowLimits.recentTransactions.rows(for: family)
        guard let snapshot = WidgetSnapshotStore.standard()?.read(),
              snapshot.isForMonth(containing: .now) else {
            return RecentTransactionsEntry(date: .now, balancesHidden: false, transactions: [], hasSnapshot: false)
        }
        return RecentTransactionsEntry(
            date: snapshot.generatedAt,
            balancesHidden: snapshot.balancesHidden,
            transactions: snapshot.latestTransactions(limit: limit),
            hasSnapshot: true
        )
    }
}

struct RecentTransactionsWidgetView: View {
    @Environment(\.widgetFamily) private var family
    @Environment(\.locale) private var locale

    let entry: RecentTransactionsEntry

    var body: some View {
        Group {
            if entry.transactions.isEmpty {
                emptyState
            } else {
                listLayout
            }
        }
        .containerBackground(.fill.tertiary, for: .widget)
        .widgetURL(URL(string: "actuali://accounts"))
    }

    private var emptyState: some View {
        VStack(spacing: 4) {
            Image(systemName: "list.bullet.rectangle")
                .font(.title3)
                .foregroundStyle(.secondary)
            Text(entry.hasSnapshot
                ? String(localized: "No transactions yet")
                : String(localized: "Open Actuali to load your budget"))
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
    }

    /// One-line rows under the header. Small's narrow rows leave out the
    /// date and keep only the category's emoji, so the payee gets the width
    /// and three rows fit. Newest transactions win when the height runs out.
    private var listLayout: some View {
        VStack(alignment: .leading, spacing: 6) {
            // Small's shorter title: the full one truncates there.
            WidgetHeader(
                title: family == .systemSmall ? String(localized: "Recent") : String(localized: "Recent Transactions"),
                icon: "list.bullet.rectangle"
            )
            WidgetFittedRows(items: entry.transactions, spacing: family == .systemSmall ? 4 : 6) { transaction in
                Group {
                    if family == .systemSmall {
                        smallRow(transaction)
                    } else {
                        WidgetDatedRow(
                            title: transaction.payeeName ?? "",
                            categoryLabels: transaction.categoryLabels,
                            date: transaction.formattedDate(locale: locale),
                            amount: transaction.formattedAmount,
                            amountColor: transaction.amountColor(hidden: entry.balancesHidden)
                        )
                    }
                }
                .accessibilityIdentifier("recentTransactionsWidget.transactionRow")
            }
            Spacer(minLength: 0)
            WidgetUpdatedFooter(date: entry.date)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func smallRow(_ transaction: WidgetTransaction) -> some View {
        HStack(spacing: 4) {
            if let emoji = transaction.categoryEmoji {
                Text(emoji)
                    .font(.caption)
                    .fixedSize()
            }
            Text(transaction.payeeName ?? "")
                .font(.caption.weight(.medium))
                .lineLimit(1)
                // The payee takes all the width the emoji and amount leave.
                .frame(maxWidth: .infinity, alignment: .leading)
            // Truncate the payee, never the amount.
            Text(transaction.formattedAmount)
                .font(.caption.weight(.semibold))
                .monospacedDigit()
                .lineLimit(1)
                .fixedSize()
                .foregroundStyle(transaction.amountColor(hidden: entry.balancesHidden))
        }
    }
}
