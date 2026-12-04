import AppIntents
import SwiftUI
import WidgetKit

#if canImport(WidgetKit, _version: 749)
/// One at-a-glance summary of every other widget's headline data, so it
/// only makes sense at Extra Large Portrait — itself iOS 27-only, hence the
/// availability on the whole widget rather than a family check.
@available(iOS 27.0, *)
struct OverviewWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(
            kind: "OverviewWidget",
            intent: SelectCategoriesIntent.self,
            provider: OverviewProvider()
        ) { entry in
            OverviewWidgetView(entry: entry)
        }
        .configurationDisplayName(String(localized: "Overview"))
        .description(String(localized: "Net worth, budget, accounts, categories, transactions, and bills at a glance."))
        .supportedFamilies([.systemExtraLargePortrait])
    }
}
#endif

struct OverviewEntry: TimelineEntry {
    let date: Date
    let balancesHidden: Bool
    let netWorth: Int?
    let formattedNetWorth: String?
    let toBudget: Int?
    /// nil for tracking budgets, which have no To Budget.
    let formattedToBudget: String?
    let formattedTotalSpending: String?
    let formattedTotalBudgeted: String?
    let spentFraction: Double
    let isOverbudget: Bool
    let accounts: [WidgetAccountBalance]
    let categories: [WidgetCategoryBalance]
    let transactions: [WidgetTransaction]
    let bills: [WidgetBillItem]
    let hasSnapshot: Bool

    static let sample = OverviewEntry(
        date: .now,
        balancesHidden: false,
        netWorth: 4_903_150,
        formattedNetWorth: "$49,031.50",
        toBudget: 62900,
        formattedToBudget: "$629.00",
        formattedTotalSpending: "$1,842.00",
        formattedTotalBudgeted: "$3,200.00",
        spentFraction: 184_200 / 320_000,
        isOverbudget: false,
        accounts: Array(AccountBalanceEntry.sample.accounts.prefix(3)),
        categories: CategoryBalanceEntry.sample.categories,
        transactions: RecentTransactionsEntry.sample.transactions,
        bills: UpcomingBillsEntry.sample.bills,
        hasSnapshot: true
    )

    static let empty = OverviewEntry(
        date: .now, balancesHidden: false, netWorth: nil, formattedNetWorth: nil, toBudget: nil,
        formattedToBudget: nil, formattedTotalSpending: nil, formattedTotalBudgeted: nil,
        spentFraction: 0, isOverbudget: false, accounts: [], categories: [], transactions: [], bills: [],
        hasSnapshot: false
    )
}

struct OverviewProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> OverviewEntry {
        .sample
    }

    func snapshot(for configuration: SelectCategoriesIntent, in context: Context) async -> OverviewEntry {
        context.isPreview ? .sample : entry(for: configuration)
    }

    func timeline(for configuration: SelectCategoriesIntent, in context: Context) async -> Timeline<OverviewEntry> {
        let nextMidnight = Calendar.current.startOfDay(for: .now.addingTimeInterval(86400))
        return Timeline(entries: [entry(for: configuration)], policy: .after(nextMidnight))
    }

    /// Fixed section sizes (WidgetRowLimits.overview): one family, so no per-family limits.
    private func entry(for configuration: SelectCategoriesIntent) -> OverviewEntry {
        guard let snapshot = WidgetSnapshotStore.standard()?.read(),
              snapshot.isForMonth(containing: .now) else {
            return .empty
        }
        return OverviewEntry(
            date: snapshot.generatedAt,
            balancesHidden: snapshot.balancesHidden,
            netWorth: snapshot.netWorth,
            formattedNetWorth: snapshot.formattedNetWorth,
            toBudget: snapshot.toBudget,
            formattedToBudget: snapshot.formattedToBudget,
            formattedTotalSpending: snapshot.formattedTotalSpending,
            formattedTotalBudgeted: snapshot.formattedTotalBudgeted,
            spentFraction: snapshot.spentFraction,
            isOverbudget: snapshot.isOverbudget,
            accounts: snapshot.accounts(matching: [], limit: WidgetRowLimits.overview.accounts),
            categories: snapshot.categories(
                matching: (configuration.categories ?? []).map(\.id), limit: WidgetRowLimits.overview.categories
            ),
            transactions: snapshot.latestTransactions(limit: WidgetRowLimits.overview.transactions),
            bills: snapshot.nextBills(limit: WidgetRowLimits.overview.bills),
            hasSnapshot: true
        )
    }
}

struct OverviewWidgetView: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.locale) private var locale

    let entry: OverviewEntry

    var body: some View {
        Group {
            if entry.hasSnapshot {
                // Thirteen rows under the headline overfill the widget above
                // X Large text. Drop trailing rows first, as the list widgets
                // do, so the user's text size holds: every section shrinks
                // toward one row, the longest first. Only if a row per
                // section still overflows does the text step down.
                ViewThatFits(in: .vertical) {
                    ForEach(rowLimitLadder, id: \.self) { limits in
                        content(limits: limits)
                    }
                    content(limits: Self.oneRowEach).dynamicTypeSize(...DynamicTypeSize.xxLarge)
                    content(limits: Self.oneRowEach).dynamicTypeSize(...DynamicTypeSize.xLarge)
                    content(limits: Self.oneRowEach).dynamicTypeSize(...DynamicTypeSize.large)
                }
            } else {
                emptyState
            }
        }
        .containerBackground(.fill.tertiary, for: .widget)
        .widgetURL(URL(string: "actuali://budget"))
    }

    private var emptyState: some View {
        VStack(spacing: 4) {
            Image(systemName: "square.grid.2x2")
                .font(.title3)
                .foregroundStyle(.secondary)
            Text(String(localized: "Open Actuali to load your budget"))
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
    }

    private static let oneRowEach = [1, 1, 1, 1]

    /// Section caps (accounts, categories, transactions, bills) from every
    /// row down to one each, a row at a time from the longest section, the
    /// later one on a tie, so the widget keeps as many rows as fit.
    /// Categories counts as a row shorter than it is, so it keeps one more
    /// row than the other sections when the height runs out.
    private var rowLimitLadder: [[Int]] {
        var limits = [entry.accounts.count, entry.categories.count, entry.transactions.count, entry.bills.count]
            .map { max($0, 1) }
        var ladder = [limits]
        let weight = { (section: Int) in limits[section] - (section == 1 ? 1 : 0) }
        // max(by:) keeps the first of equal elements, so walking the indices
        // backwards picks the later section on a tie.
        while let longest = limits.indices.reversed().filter({ limits[$0] > 1 }).max(by: { weight($0) < weight($1) }) {
            limits[longest] -= 1
            ladder.append(limits)
        }
        return ladder
    }

    /// `limits` caps each section in order: accounts, categories,
    /// transactions, bills.
    private func content(limits: [Int]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            WidgetHeader(title: String(localized: "Overview"), icon: "square.grid.2x2")
            headline
            section(String(localized: "Accounts"), icon: "building.columns", empty: String(localized: "No accounts to show"), rows: entry.accounts, limit: limits[0]) { account in
                row(account.name, amount: account.formattedBalance, color: signColor(account.balance < 0 ? .red : .primary)) {
                    WidgetRowSymbol(systemName: AccountBalanceWidgetView.iconName(for: account.type))
                }
                .accessibilityIdentifier("overviewWidget.accountRow")
            }
            section(String(localized: "Categories"), icon: "chart.pie", empty: String(localized: "No categories to show"), rows: entry.categories, limit: limits[1]) { category in
                row(category.name, amount: category.formattedAvailable, color: category.availableColor(hidden: entry.balancesHidden))
                    .accessibilityIdentifier("overviewWidget.categoryRow")
            }
            section(String(localized: "Recent Transactions"), icon: "list.bullet.rectangle", empty: String(localized: "No transactions yet"), rows: entry.transactions, limit: limits[2]) { transaction in
                WidgetDatedRow(title: transaction.payeeName ?? "", categoryLabels: transaction.categoryLabels,
                               date: transaction.formattedDate(locale: locale), amount: transaction.formattedAmount,
                               amountColor: transaction.amountColor(hidden: entry.balancesHidden))
                    .accessibilityIdentifier("overviewWidget.transactionRow")
            }
            section(String(localized: "Upcoming Bills"), icon: "calendar.badge.clock", empty: String(localized: "No upcoming bills"), rows: entry.bills, limit: limits[3]) { bill in
                WidgetDatedRow(title: bill.title, date: bill.formattedDueDate(locale: locale), amount: bill.formattedAmount,
                               amountColor: bill.amountColor(hidden: entry.balancesHidden), dot: bill.statusColor)
                    .accessibilityIdentifier("overviewWidget.billRow")
            }
            Spacer(minLength: 0)
            WidgetUpdatedFooter(date: entry.date)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    /// Net Worth and To Budget as a matching pair of rows, then Spent with
    /// its budgeted caption and Monthly Spending's progress bar under it.
    private var headline: some View {
        VStack(alignment: .leading, spacing: 4) {
            stat(String(localized: "Net Worth"), value: entry.formattedNetWorth,
                 color: signColor(entry.netWorth.map { $0 < 0 ? .red : .green } ?? .primary))
                .accessibilityIdentifier("overviewWidget.netWorth")
            stat(String(localized: "To Budget"), value: entry.formattedToBudget,
                 color: signColor(entry.toBudget.map { $0 < 0 ? .red : .green } ?? .primary))
                .accessibilityIdentifier("overviewWidget.toBudget")
            VStack(alignment: .leading, spacing: 2) {
                // At AX 5 the caption has no room beside the amount, so it
                // goes rather than truncating (design standard, decision 10).
                // Read from this view, outside the fitting's text caps, so it
                // follows the user's setting.
                stat(String(localized: "Spent"), value: entry.formattedTotalSpending, color: signColor(entry.isOverbudget ? .red : .primary),
                     caption: dynamicTypeSize == .accessibility5 ? nil
                         : entry.formattedTotalBudgeted.map { String(format: String(localized: "of %@ budgeted", locale: locale), $0) })
                if entry.formattedTotalBudgeted != nil {
                    progressBar
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("overviewWidget.spent")
        }
        // Ideal height, so a tight fit drops rows below rather than squashing
        // these figures.
        .fixedSize(horizontal: false, vertical: true)
    }

    /// One full-width header row: the label left, the figure (and Spent's
    /// budgeted caption) right aligned on the same line.
    private func stat(_ title: String, value: String?, color: Color, caption: String? = nil) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 8)
            // No minimumScaleFactor: at the largest text sizes the widget
            // drops rows rather than shrinking text, and the caption gives way
            // before the figure.
            Text(value ?? "—")
                .font(.subheadline.weight(.semibold))
                .monospacedDigit()
                .lineLimit(1)
                .layoutPriority(1)
                .foregroundStyle(value == nil ? .secondary : color)
            if let caption {
                Text(caption)
                    .font(.caption2)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var progressBar: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.secondary.opacity(0.2))
                Capsule()
                    .fill(signColor(entry.isOverbudget ? .red : .blue))
                    .frame(width: geo.size.width * entry.spentFraction)
            }
        }
        .frame(height: 5)
        .padding(.vertical, 2)
    }

    private func section<Row: Identifiable>(
        _ title: String, icon: String, empty: String, rows: [Row], limit: Int,
        @ViewBuilder row: @escaping (Row) -> some View
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            sectionLabel(title, icon: icon)
            if rows.isEmpty {
                Text(empty)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            ForEach(rows.prefix(limit), content: row)
        }
    }

    private func sectionLabel(_ title: String, icon: String) -> some View {
        Label {
            Text(title)
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        } icon: {
            Image(systemName: icon)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    /// The leading view is the account's symbol, as in Account Balances.
    private func row(
        _ title: String, amount: String, color: Color,
        @ViewBuilder leading: () -> some View = { EmptyView() }
    ) -> some View {
        HStack(spacing: 6) {
            leading()
            Text(title)
                .font(.subheadline)
                .lineLimit(1)
            Spacer(minLength: 8)
            Text(amount)
                .font(.subheadline.weight(.semibold))
                .monospacedDigit()
                .lineLimit(1)
                // Truncate the name, never the amount, at large Dynamic Type sizes.
                .layoutPriority(1)
                .foregroundStyle(color)
        }
    }

    /// Every colour goes neutral when hidden so the mask doesn't leak a sign.
    private func signColor(_ color: Color) -> Color {
        entry.balancesHidden ? .primary : color
    }
}
