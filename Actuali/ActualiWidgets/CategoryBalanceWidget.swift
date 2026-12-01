import AppIntents
import SwiftUI
import WidgetKit

struct CategoryBalanceWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(
            kind: "CategoryBalanceWidget",
            intent: SelectCategoriesIntent.self,
            provider: CategoryBalanceProvider()
        ) { entry in
            CategoryBalanceWidgetView(entry: entry)
        }
        .configurationDisplayName(String(localized: "Category Balances"))
        .description(String(localized: "Remaining available amount for your chosen categories."))
        .supportedFamilies(WidgetFamily.systemFamilies())
    }
}

struct CategoryBalanceEntry: TimelineEntry {
    let date: Date
    let balancesHidden: Bool
    let categories: [WidgetCategoryBalance]
    let hasSnapshot: Bool
    var customStatusColors: [CategoryProgressState: CategoryStatusDotColorComponents] = [:]
    /// Whether the rows carry a bar: the widget's switch is on and there is
    /// a bar to draw (WidgetSnapshot.categoryBalances).
    var showsProgressBars = false
    var progressBarsInverted = false

    /// What the gallery and the placeholder show: the widget as it looks by
    /// default, bars included.
    static let sample = CategoryBalanceEntry(
        date: .now,
        balancesHidden: false,
        categories: [
            WidgetCategoryBalance(
                id: "dining", name: "Dining Out", available: 12350, formattedAvailable: "$123.50",
                status: .spending, amountColor: .green, progress: 0.38
            ),
            WidgetCategoryBalance(
                id: "groceries", name: "Groceries", available: 8020, formattedAvailable: "$80.20",
                status: .spending, amountColor: .green, progress: 0.8
            ),
            WidgetCategoryBalance(
                id: "fun", name: "Fun Money", available: -1550, formattedAvailable: "-$15.50",
                status: .overspent, amountColor: .red, progress: 1
            ),
            WidgetCategoryBalance(
                id: "transport", name: "Transport", available: 4000, formattedAvailable: "$40.00",
                status: .funded, amountColor: .green, progress: 0
            ),
        ],
        hasSnapshot: true,
        showsProgressBars: true
    )

    /// The sample with the rows `family` fits.
    static func sample(for family: WidgetFamily) -> CategoryBalanceEntry {
        CategoryBalanceEntry(
            date: sample.date,
            balancesHidden: false,
            categories: Array(sample.categories.prefix(WidgetRowLimits.categoryBalanceWithBars.rows(for: family))),
            hasSnapshot: true,
            showsProgressBars: true
        )
    }
}

struct CategoryBalanceProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> CategoryBalanceEntry {
        .sample(for: context.family)
    }

    func snapshot(for configuration: SelectCategoriesIntent, in context: Context) async -> CategoryBalanceEntry {
        context.isPreview ? .sample(for: context.family) : entry(for: configuration, in: context)
    }

    func timeline(for configuration: SelectCategoriesIntent, in context: Context) async -> Timeline<CategoryBalanceEntry> {
        // The app pushes reloads after every data refresh; the midnight
        // expiry only exists so a month rollover without an app launch
        // swaps stale balances for the empty state.
        let nextMidnight = Calendar.current.startOfDay(for: .now.addingTimeInterval(86400))
        return Timeline(entries: [entry(for: configuration, in: context)], policy: .after(nextMidnight))
    }

    private func entry(for configuration: SelectCategoriesIntent, in context: Context) -> CategoryBalanceEntry {
        guard let snapshot = WidgetSnapshotStore.standard()?.read(),
              snapshot.isForMonth(containing: .now) else {
            return CategoryBalanceEntry(date: .now, balancesHidden: false, categories: [], hasSnapshot: false)
        }
        let chosenIds = (configuration.categories ?? []).map(\.id)
        let balances = snapshot.categoryBalances(
            matching: chosenIds, progressBars: configuration.showProgressBars
        ) { $0.rows(for: context.family) }
        return CategoryBalanceEntry(
            date: snapshot.generatedAt,
            balancesHidden: snapshot.balancesHidden,
            categories: balances.categories,
            hasSnapshot: true,
            customStatusColors: snapshot.customStatusColors ?? [:],
            showsProgressBars: balances.showsProgressBars,
            progressBarsInverted: snapshot.progressBarsInverted ?? false
        )
    }
}

struct CategoryBalanceWidgetView: View {
    @Environment(\.widgetFamily) private var family

    let entry: CategoryBalanceEntry

    var body: some View {
        Group {
            if entry.categories.isEmpty {
                emptyState
            } else if family == .systemSmall {
                smallLayout(entry.categories[0])
            } else {
                listLayout
            }
        }
        .containerBackground(.fill.tertiary, for: .widget)
        .widgetURL(URL(string: "actuali://budget"))
    }

    private var emptyState: some View {
        VStack(spacing: 4) {
            Image(systemName: "chart.pie")
                .font(.title3)
                .foregroundStyle(.secondary)
            Text(entry.hasSnapshot ? String(localized: "No categories to show") : String(localized: "Open Actuali to load your budget"))
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
    }

    private func smallLayout(_ category: WidgetCategoryBalance) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(category.name)
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
                .lineLimit(2)
            Spacer(minLength: 0)
            Text(category.formattedAvailable)
                .font(.title2.weight(.semibold))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .foregroundStyle(category.availableColor(hidden: entry.balancesHidden))
            Text(String(localized: "available"))
                .font(.caption2)
                .foregroundStyle(.tertiary)
            // One category has no rows to line up, so a hidden bar leaves no gap.
            if entry.showsProgressBars, category.progress != nil {
                progressBar(category)
                    .padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    /// Medium, large, and extra-large portrait share one single-column list;
    /// only the provider's row limit differs per family.
    private var listLayout: some View {
        VStack(alignment: .leading, spacing: 6) {
            // Drop trailing rows rather than clip them when Dynamic Type or a
            // small phone leaves less height than the row limit needs. The
            // first categories in the user's order win.
            ViewThatFits(in: .vertical) {
                ForEach((1...entry.categories.count).reversed(), id: \.self) { count in
                    categoryRows(entry.categories.prefix(count))
                }
            }
            // Before a whole row drops, the rows may run 4pt into the gap
            // above the "Updated" line: one text size above the default,
            // Medium's rows overshoot by only a point or two.
            .padding(.bottom, -4)
            // Claim the height before the Spacer below, or the VStack splits
            // it between them and drops a row that fits.
            .layoutPriority(1)
            Spacer(minLength: 0)
            WidgetUpdatedFooter(date: entry.date)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func categoryRows(_ categories: ArraySlice<WidgetCategoryBalance>) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(categories) { category in
                if let rowIdentifier {
                    categoryRow(category).accessibilityIdentifier(rowIdentifier)
                } else {
                    categoryRow(category)
                }
            }
        }
    }

    private func categoryRow(_ category: WidgetCategoryBalance) -> some View {
        // 3pt to the bar: three rows with bars are then exactly as tall as the
        // four without, which Medium is sized to fit on the smallest phone.
        VStack(alignment: .leading, spacing: 3) {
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
            if entry.showsProgressBars {
                progressBar(category)
            }
        }
    }

    /// The Budget tab's bar in the category's status color. A category with
    /// nothing budgeted or spent keeps an empty track where the Budget tab
    /// draws none, so the rows, and how many fit, don't change as the month
    /// fills in. A bar the user hid in the Budget tab leaves its gap, so
    /// every row has the same height. The status doesn't rest on color
    /// alone, which tinted and clear modes flatten: the fill and the amount
    /// above it carry it too.
    @ViewBuilder
    private func progressBar(_ category: WidgetCategoryBalance) -> some View {
        if let status = category.status, let progress = category.progress {
            CategoryProgressTrack(
                fraction: progress,
                color: status.color(custom: entry.customStatusColors[status]),
                state: status,
                inverted: entry.progressBarsInverted
            )
            .accessibilityElement()
            // The gallery's sample rows carry no status text to read out.
            .accessibilityLabel(category.statusText ?? "")
            .accessibilityHidden(category.statusText == nil)
        } else {
            Color.clear
                .frame(height: CategoryProgressTrack.height)
        }
    }

    /// Medium rows stay untagged.
    private var rowIdentifier: String? {
        if family == .systemLarge {
            return "widgetLarge.categoryRow"
        }
        if family.isExtraLargePortrait {
            return "widgetExtraLarge.categoryRow"
        }
        return nil
    }
}
