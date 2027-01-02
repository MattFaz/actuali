import SwiftUI
import WidgetKit

struct SpendingSummaryEntry: TimelineEntry {
    let date: Date
    let balancesHidden: Bool
    let spentFraction: Double
    let isOverbudget: Bool
    let formattedTotalSpent: String?
    let formattedTotalBudgeted: String?
    /// Small's caption figure, without cents so it doesn't truncate.
    let formattedTotalBudgetedWholeUnits: String?
    let formattedTotalIncome: String?
    /// The budget's first categories in budget order, capped per family.
    let categories: [WidgetCategoryBalance]
    let hasSnapshot: Bool
    /// The one picked group's name, for the header; nil otherwise.
    var groupName: String?

    static let sample = SpendingSummaryEntry(
        date: .now,
        balancesHidden: false,
        spentFraction: 184_200 / 320_000,
        isOverbudget: false,
        formattedTotalSpent: "$1,842.00",
        formattedTotalBudgeted: "$3,200.00",
        formattedTotalBudgetedWholeUnits: "$3,200",
        formattedTotalIncome: "$4,500.00",
        categories: CategoryBalanceEntry.sample.categories,
        hasSnapshot: true
    )
}

extension SpendingSummaryEntry {
    /// `groupIds` is the edit sheet's Category Groups choice.
    static func current(for family: WidgetFamily, groupIds: [String] = []) -> SpendingSummaryEntry {
        // Small and Medium show totals only.
        let limit = WidgetRowLimits.spendingSummary.rows(for: family)
        guard let snapshot = WidgetSnapshotStore.standard()?.read(),
              snapshot.isForMonth(containing: .now) else {
            return SpendingSummaryEntry(
                date: .now,
                balancesHidden: false,
                spentFraction: 0,
                isOverbudget: false,
                formattedTotalSpent: nil,
                formattedTotalBudgeted: nil,
                formattedTotalBudgetedWholeUnits: nil,
                formattedTotalIncome: nil,
                categories: [],
                hasSnapshot: false
            )
        }
        // The snapshot's preformatted totals cover the whole budget, so a
        // group-filtered widget sums raw cents and formats them here.
        // Income isn't group-scoped, so that block drops. A selection
        // matching nothing, or no amount format to format a sum with,
        // falls through to the whole-budget figures below.
        if snapshot.hasCategories(inGroupIds: groupIds), let amountFormat = snapshot.amountFormat {
            let totals = snapshot.totals(forGroupIds: groupIds)
            let categories = snapshot.categories(inGroupIds: groupIds, limit: limit)
            return SpendingSummaryEntry(
                date: snapshot.generatedAt,
                balancesHidden: snapshot.balancesHidden,
                spentFraction: totals.spentFraction,
                isOverbudget: totals.isOverbudget,
                formattedTotalSpent: amountFormat.formatted(
                    totals.spent, hidden: snapshot.balancesHidden, locale: .autoupdatingCurrent
                ),
                formattedTotalBudgeted: amountFormat.formatted(
                    totals.budgeted, hidden: snapshot.balancesHidden, locale: .autoupdatingCurrent
                ),
                formattedTotalBudgetedWholeUnits: amountFormat.formattedWholeUnits(
                    totals.budgeted, hidden: snapshot.balancesHidden, locale: .autoupdatingCurrent
                ),
                formattedTotalIncome: nil,
                categories: categories,
                hasSnapshot: true,
                groupName: groupIds.count == 1 ? categories.first?.groupName : nil
            )
        }
        return SpendingSummaryEntry(
            date: snapshot.generatedAt,
            balancesHidden: snapshot.balancesHidden,
            spentFraction: snapshot.spentFraction,
            isOverbudget: snapshot.isOverbudget,
            formattedTotalSpent: snapshot.formattedTotalSpent,
            formattedTotalBudgeted: snapshot.formattedTotalBudgeted,
            formattedTotalBudgetedWholeUnits: snapshot.formattedTotalBudgetedWholeUnits,
            formattedTotalIncome: snapshot.formattedTotalIncome,
            categories: snapshot.categories(matching: [], limit: limit),
            hasSnapshot: true
        )
    }
}

struct SpendingSummaryWidgetView: View {
    @Environment(\.widgetFamily) private var family
    @Environment(\.locale) private var locale

    let entry: SpendingSummaryEntry

    var body: some View {
        Group {
            if !entry.hasSnapshot {
                emptyState
            } else if family == .systemSmall {
                // The wrapped label, figure, progress, two-line caption and
                // footer outgrow Small above X Large text, truncating the
                // label, so its text stops growing there, as Medium's does.
                smallLayout
                    .dynamicTypeSize(...DynamicTypeSize.xLarge)
            } else if family.isLarge {
                listLayout
            } else {
                // The header figure over two stacked stat blocks outgrows
                // Medium's height above X Large text and clips the header
                // and footer, so its text stops growing there. ViewThatFits
                // can't step it down: it measures against the uninset
                // widget height and accepts the overflowing layout.
                mediumLayout
                    .dynamicTypeSize(...DynamicTypeSize.xLarge)
            }
        }
        .containerBackground(.fill.tertiary, for: .widget)
        .widgetURL(URL(string: "actuali://budget"))
    }

    private var emptyState: some View {
        VStack(spacing: 4) {
            Image(systemName: "creditcard")
                .font(.title3)
                .foregroundStyle(.secondary)
            Text(String(localized: "Open Actuali to load your budget"))
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
    }

    /// The spent figure rides on the header line, or under the label in
    /// Small.
    private var header: some View {
        WidgetHeader(
            title: entry.groupName ?? String(localized: "Monthly Spending"),
            icon: "creditcard",
            figure: entry.formattedTotalSpent ?? "—",
            figureColor: spendingColor
        )
        .accessibilityIdentifier("spendingSummaryWidget.spent")
    }

    private var smallLayout: some View {
        VStack(alignment: .leading, spacing: 2) {
            header
            Spacer(minLength: 0)
            // Without cents, falling back to the full figure for a snapshot
            // written before the whole-units one existed.
            if let formattedBudget = entry.formattedTotalBudgetedWholeUnits ?? entry.formattedTotalBudgeted {
                progressBar(height: 5)
                budgetedCaption(formattedBudget)
            } else {
                Text(String(localized: "This Month"))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            WidgetUpdatedFooter(date: entry.date)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    /// The header spans the width; progress sits under it on the left, with
    /// the Income and Budgeted blocks on the right.
    private var mediumLayout: some View {
        VStack(alignment: .leading, spacing: 4) {
            header
            Spacer(minLength: 0)
            HStack(alignment: .bottom, spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    if let formattedBudget = entry.formattedTotalBudgeted {
                        progressBar(height: 6)
                        budgetedCaption(formattedBudget)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                VStack(alignment: .trailing, spacing: 8) {
                    if let income = entry.formattedTotalIncome {
                        statBlock(title: String(localized: "Income"), value: income, color: .green)
                    }
                    if let budgeted = entry.formattedTotalBudgeted {
                        statBlock(title: String(localized: "Budgeted"), value: budgeted, color: .primary)
                    }
                }
            }
            Spacer(minLength: 0)
            WidgetUpdatedFooter(date: entry.date)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    /// Large and Extra Large Portrait: Medium's header and progress at the
    /// top, then as many of the budget's categories as fit.
    private var listLayout: some View {
        VStack(alignment: .leading, spacing: 6) {
            header
            if let formattedBudget = entry.formattedTotalBudgeted {
                progressBar(height: 6)
                budgetedCaption(formattedBudget)
                    .accessibilityIdentifier("spendingSummaryWidget.budgeted")
            }
            if entry.categories.isEmpty {
                Text(String(localized: "No categories to show"))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            WidgetFittedRows(items: entry.categories) { category in
                categoryRow(category)
                    .accessibilityIdentifier("spendingSummaryWidget.categoryRow")
            }
            Spacer(minLength: 0)
            WidgetUpdatedFooter(date: entry.date)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func budgetedCaption(_ formattedBudget: String) -> some View {
        Text(String(
            format: String(localized: "of %@ budgeted", locale: locale),
            formattedBudget
        ))
        .font(.caption2)
        .monospacedDigit()
        .foregroundStyle(.secondary)
        // Small's narrow caption wraps rather than truncate at large text,
        // and claims both lines before the Spacer above it takes the height.
        .lineLimit(family == .systemSmall ? 2 : 1)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func categoryRow(_ category: WidgetCategoryBalance) -> some View {
        HStack {
            Text(category.name)
                .font(.subheadline)
                .lineLimit(1)
            Spacer(minLength: 8)
            Text(category.formattedAvailable)
                .font(.subheadline.weight(.semibold))
                .monospacedDigit()
                .lineLimit(1)
                // Truncate the name, never the balance, at large Dynamic Type sizes.
                .layoutPriority(1)
                .foregroundStyle(category.availableColor(hidden: entry.balancesHidden))
        }
    }

    private func progressBar(height: CGFloat) -> some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.secondary.opacity(0.2))
                    .frame(height: height)
                Capsule()
                    .fill(progressColor)
                    .frame(width: geo.size.width * entry.spentFraction, height: height)
            }
        }
        .frame(height: height)
        .padding(.vertical, 2)
    }

    private func statBlock(title: String, value: String, color: Color) -> some View {
        VStack(alignment: .trailing, spacing: 1) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(entry.balancesHidden ? .primary : color)
        }
    }

    private var spendingColor: Color {
        if entry.balancesHidden {
            return .primary
        }
        return entry.isOverbudget ? .red : .primary
    }

    private var progressColor: Color {
        if entry.balancesHidden {
            return .primary
        }
        return entry.isOverbudget ? .red : .blue
    }
}
