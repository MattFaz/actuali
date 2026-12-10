import SwiftUI
import WidgetKit

struct UpcomingBillsWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(
            kind: "UpcomingBillsWidget",
            provider: UpcomingBillsProvider()
        ) { entry in
            UpcomingBillsWidgetView(entry: entry)
        }
        .configurationDisplayName(String(localized: "Upcoming Bills"))
        .description(String(localized: "Scheduled bills and upcoming transactions."))
        .supportedFamilies(WidgetFamily.systemFamilies())
    }
}

struct UpcomingBillsEntry: TimelineEntry {
    let date: Date
    let balancesHidden: Bool
    let bills: [WidgetBillItem]
    let hasSnapshot: Bool

    static let sample = UpcomingBillsEntry(
        date: .now,
        balancesHidden: false,
        bills: [
            WidgetBillItem(id: "1", title: "Electric Utility", amount: -8500, formattedAmount: "$85.00", dueDay: 29, dueMonth: 10, dueYear: 2026, status: .due),
            WidgetBillItem(id: "2", title: "Internet", amount: -6000, formattedAmount: "$60.00", dueDay: 2, dueMonth: 11, dueYear: 2026, status: .upcoming),
            WidgetBillItem(id: "3", title: "Rent", amount: -120_000, formattedAmount: "$1,200.00", dueDay: 5, dueMonth: 11, dueYear: 2026, status: .upcoming),
        ],
        hasSnapshot: true
    )
}

struct UpcomingBillsProvider: TimelineProvider {
    func placeholder(in context: Context) -> UpcomingBillsEntry {
        .sample
    }

    func getSnapshot(in context: Context, completion: @escaping (UpcomingBillsEntry) -> Void) {
        completion(context.isPreview ? .sample : currentEntry(for: context.family))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<UpcomingBillsEntry>) -> Void) {
        let nextMidnight = Calendar.current.startOfDay(for: .now.addingTimeInterval(86400))
        completion(Timeline(entries: [currentEntry(for: context.family)], policy: .after(nextMidnight)))
    }

    private func currentEntry(for family: WidgetFamily) -> UpcomingBillsEntry {
        let limit = WidgetRowLimits.upcomingBills.rows(for: family)
        guard let snapshot = WidgetSnapshotStore.standard()?.read(),
              snapshot.isForMonth(containing: .now) else {
            return UpcomingBillsEntry(date: .now, balancesHidden: false, bills: [], hasSnapshot: false)
        }
        return UpcomingBillsEntry(
            date: snapshot.generatedAt,
            balancesHidden: snapshot.balancesHidden,
            bills: snapshot.nextBills(limit: limit),
            hasSnapshot: true
        )
    }
}

struct UpcomingBillsWidgetView: View {
    @Environment(\.widgetFamily) private var family
    @Environment(\.locale) private var locale

    let entry: UpcomingBillsEntry

    var body: some View {
        Group {
            if entry.bills.isEmpty {
                emptyState
            } else if family == .systemSmall {
                smallLayout(bill: entry.bills[0])
            } else {
                listLayout
            }
        }
        .containerBackground(.fill.tertiary, for: .widget)
        .widgetURL(URL(string: "actuali://budget"))
    }

    private var emptyState: some View {
        VStack(spacing: 4) {
            Image(systemName: "calendar.badge.clock")
                .font(.title3)
                .foregroundStyle(.secondary)
            Text(entry.hasSnapshot
                ? String(localized: "No upcoming bills")
                : String(localized: "Open Actuali to load your budget"))
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
    }

    /// Largest Transactions Small's order: the amount, then the bill's row
    /// with its date (and how due it is) on the line under the name.
    private func smallLayout(bill: WidgetBillItem) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            header
            Spacer(minLength: 0)
            Text(bill.formattedAmount)
                .font(.title2.weight(.semibold))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .foregroundStyle(bill.amountColor(hidden: entry.balancesHidden))
            HStack(spacing: 8) {
                Circle()
                    .fill(bill.statusColor)
                    .frame(width: 6, height: 6)
                Text(bill.title)
                    .font(.caption.weight(.medium))
                    .lineLimit(1)
            }
            HStack(spacing: 4) {
                Text(bill.formattedDueDate(locale: locale))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                if bill.status == .overdue {
                    Text(String(localized: "Overdue"))
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.red)
                } else if bill.status == .due {
                    Text(String(localized: "Due"))
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.orange)
                }
            }
            .lineLimit(1)
            // Under the name, past the dot, as in the list rows.
            .padding(.leading, 14)
            Spacer(minLength: 0)
            WidgetUpdatedFooter(date: entry.date)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    /// Medium, large, and extra-large portrait share this list: Medium's
    /// three bills, or as many as fit. Soonest bills win.
    private var listLayout: some View {
        VStack(alignment: .leading, spacing: 6) {
            header
            WidgetFittedRows(items: entry.bills) { bill in
                WidgetDatedRow(
                    title: bill.title,
                    date: bill.formattedDueDate(locale: locale),
                    amount: bill.formattedAmount,
                    amountColor: bill.amountColor(hidden: entry.balancesHidden),
                    dot: bill.statusColor
                )
                .accessibilityIdentifier("upcomingBillsWidget.billRow")
            }
            Spacer(minLength: 0)
            WidgetUpdatedFooter(date: entry.date)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var header: some View {
        WidgetHeader(title: String(localized: "Upcoming Bills"), icon: "calendar.badge.clock")
    }
}
