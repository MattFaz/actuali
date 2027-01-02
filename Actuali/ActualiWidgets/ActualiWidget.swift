import AppIntents
import SwiftUI
import WidgetKit

/// The one Home Screen widget: Signature by default, or any of the other
/// types, picked in its settings. The families are the suite's own
/// (`WidgetFamily.systemFamilies()`): Small, Medium and Large, plus Extra
/// Large Portrait on iOS 27.
struct ActualiWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(
            // Permanent: saved placements are keyed to the kind. It is
            // Signature Dark's, so those placements become this widget.
            kind: ActualiWidgetType.kind,
            intent: SignatureDarkConfigurationIntent.self,
            provider: ActualiProvider()
        ) { entry in
            ActualiWidgetView(entry: entry)
        }
        .configurationDisplayName(String(localized: "Actuali"))
        .description(String(localized: "Your month at a glance. More styles are available when you edit this widget."))
        .supportedFamilies(WidgetFamily.systemFamilies())
    }
}

// MARK: - Configuration

extension ActualiWidgetType: AppEnum {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Type"
    static let caseDisplayRepresentations: [ActualiWidgetType: DisplayRepresentation] = [
        .signature: "Signature",
        .accountBalances: "Account Balances",
        .categoryBalances: "Category Balances",
        .netWorth: "Net Worth",
        .toBeBudgeted: "To Be Budgeted",
        .upcomingBills: "Upcoming Bills",
        .monthlySpending: "Monthly Spending",
        .recentTransactions: "Recent Transactions",
        .topSpending: "Top Spending",
        .dailyBurnRate: "Daily Burn Rate",
        .spendingVsLastMonth: "Spending vs Last Month",
        .largestTransactions: "Largest Transactions",
        .overspentAlerts: "Overspent Alerts",
    ]
}

/// The widget's settings. Permanent name: WidgetKit keys saved settings to
/// the intent type, so this is Signature Dark's, evolved in place, and its
/// placements keep their Accounts and Categories.
struct SignatureDarkConfigurationIntent: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Actuali"
    static let description = IntentDescription("Your month at a glance. More styles are available when you edit this widget.")

    @Parameter(title: "Type", default: .signature)
    var type: ActualiWidgetType

    /// Purple Automatic, so a carried-over Signature Dark placement follows
    /// the system appearance.
    @Parameter(title: "Theme", default: .dynamic)
    var theme: SignatureVariant

    /// Signature's, above Categories, as in Overview. nil / empty falls back
    /// to the on-budget accounts.
    @Parameter(title: "Accounts")
    var accounts: [WidgetAccountEntity]?

    /// Signature's. nil / empty falls back to the budget's first categories.
    @Parameter(title: "Categories")
    var categories: [WidgetCategoryEntity]?

    /// Account Balances' own, so a choice never carries across types.
    @Parameter(title: "Accounts")
    var balanceAccounts: [WidgetAccountEntity]?

    /// Category Balances' own, likewise.
    @Parameter(title: "Categories")
    var balanceCategories: [WidgetCategoryEntity]?

    /// Category Balances' groups; when picked, they win over Categories.
    @Parameter(title: "Category Groups")
    var balanceCategoryGroups: [WidgetCategoryGroupEntity]?

    /// Monthly Spending's own; nil / empty totals the whole budget.
    @Parameter(title: "Category Groups")
    var spendingCategoryGroups: [WidgetCategoryGroupEntity]?

    /// Category Balances: each category's Budget tab progress bar under its
    /// row. The app's own Budget Progress Bars setting doesn't affect it;
    /// that one is for the Budget tab.
    @Parameter(title: "Budget Progress Bars", default: true)
    var showsProgressBars: Bool

    /// Only the chosen type's settings, so selections never carry across types.
    static var parameterSummary: some ParameterSummary {
        Switch(\.$type) {
            Case(.signature) {
                Summary {
                    \.$type
                    \.$theme
                    \.$accounts
                    \.$categories
                }
            }
            Case(.accountBalances) {
                Summary {
                    \.$type
                    \.$balanceAccounts
                }
            }
            Case(.categoryBalances) {
                Summary {
                    \.$type
                    \.$balanceCategories
                    \.$balanceCategoryGroups
                    \.$showsProgressBars
                }
            }
            Case(.monthlySpending) {
                Summary {
                    \.$type
                    \.$spendingCategoryGroups
                }
            }
            DefaultCase {
                Summary {
                    \.$type
                }
            }
        }
    }
}

// MARK: - Timeline

struct ActualiEntry: TimelineEntry {
    let content: Content

    enum Content {
        case signature(SignatureEntry, theme: SignatureVariant)
        case accountBalances(AccountBalanceEntry)
        case categoryBalances(CategoryBalanceEntry)
        case netWorth(NetWorthEntry)
        case toBeBudgeted(ToBeBudgetedEntry)
        case upcomingBills(UpcomingBillsEntry)
        case monthlySpending(SpendingSummaryEntry)
        case recentTransactions(RecentTransactionsEntry)
        case topSpending(TopSpendingEntry)
        case dailyBurnRate(DailyBurnRateEntry)
        case spendingVsLastMonth(SpendingComparisonEntry)
        case largestTransactions(LargestTransactionsEntry)
        case overspentAlerts(OverspentAlertsEntry)
    }

    init(_ content: Content) {
        self.content = content
    }

    var date: Date {
        switch content {
        case .signature(let entry, _): entry.date
        case .accountBalances(let entry): entry.date
        case .categoryBalances(let entry): entry.date
        case .netWorth(let entry): entry.date
        case .toBeBudgeted(let entry): entry.date
        case .upcomingBills(let entry): entry.date
        case .monthlySpending(let entry): entry.date
        case .recentTransactions(let entry): entry.date
        case .topSpending(let entry): entry.date
        case .dailyBurnRate(let entry): entry.date
        case .spendingVsLastMonth(let entry): entry.date
        case .largestTransactions(let entry): entry.date
        case .overspentAlerts(let entry): entry.date
        }
    }
}

struct ActualiProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> ActualiEntry {
        ActualiEntry(.signature(.sample(tab: .overview), theme: .dynamic))
    }

    func snapshot(for configuration: SignatureDarkConfigurationIntent, in context: Context) async -> ActualiEntry {
        context.isPreview ? sample(for: configuration) : entries(for: configuration, family: context.family)[0]
    }

    /// Signature's entries step through the day for its freshness gate and
    /// tab lapse. Every other type holds one entry until midnight: the app
    /// pushes reloads after every data refresh, and the midnight expiry is
    /// there so a new day or month without an app launch isn't shown stale.
    func timeline(for configuration: SignatureDarkConfigurationIntent, in context: Context) async -> Timeline<ActualiEntry> {
        let entries = entries(for: configuration, family: context.family)
        let refresh = configuration.type == .signature
            ? entries.last?.date ?? .now
            : Calendar.current.startOfDay(for: .now.addingTimeInterval(86400))
        return Timeline(entries: entries, policy: .after(refresh))
    }

    /// Each type reads only its own settings.
    private func entries(for configuration: SignatureDarkConfigurationIntent, family: WidgetFamily) -> [ActualiEntry] {
        let content: ActualiEntry.Content
        switch configuration.type {
        case .signature:
            return SignatureEntry.timeline(
                accountIds: (configuration.accounts ?? []).map(\.id),
                categoryIds: (configuration.categories ?? []).map(\.id),
                family: family
            ).map { ActualiEntry(.signature($0, theme: configuration.theme)) }
        case .accountBalances:
            content = .accountBalances(.current(accountIds: (configuration.balanceAccounts ?? []).map(\.id), family: family))
        case .categoryBalances:
            content = .categoryBalances(.current(
                categoryIds: (configuration.balanceCategories ?? []).map(\.id),
                groupIds: (configuration.balanceCategoryGroups ?? []).map(\.id),
                showsProgressBars: configuration.showsProgressBars,
                family: family
            ))
        case .netWorth: content = .netWorth(.current(for: family))
        case .toBeBudgeted: content = .toBeBudgeted(.current(for: family))
        case .upcomingBills: content = .upcomingBills(.current(for: family))
        case .monthlySpending:
            content = .monthlySpending(.current(
                for: family, groupIds: (configuration.spendingCategoryGroups ?? []).map(\.id)
            ))
        case .recentTransactions: content = .recentTransactions(.current(for: family))
        case .topSpending: content = .topSpending(.current(for: family))
        case .dailyBurnRate: content = .dailyBurnRate(.current())
        case .spendingVsLastMonth: content = .spendingVsLastMonth(.current())
        case .largestTransactions: content = .largestTransactions(.current(for: family))
        case .overspentAlerts: content = .overspentAlerts(.current())
        }
        return [ActualiEntry(content)]
    }

    /// The gallery's preview: each type's sample, never the user's figures.
    private func sample(for configuration: SignatureDarkConfigurationIntent) -> ActualiEntry {
        let content: ActualiEntry.Content = switch configuration.type {
        case .signature: .signature(.sample(tab: .overview), theme: configuration.theme)
        case .accountBalances: .accountBalances(.sample)
        case .categoryBalances: .categoryBalances(.sample)
        case .netWorth: .netWorth(.sample)
        case .toBeBudgeted: .toBeBudgeted(.sample)
        case .upcomingBills: .upcomingBills(.sample)
        case .monthlySpending: .monthlySpending(.sample)
        case .recentTransactions: .recentTransactions(.sample)
        case .topSpending: .topSpending(.sample)
        case .dailyBurnRate: .dailyBurnRate(.sample)
        case .spendingVsLastMonth: .spendingVsLastMonth(.sample)
        case .largestTransactions: .largestTransactions(.sample)
        case .overspentAlerts: .overspentAlerts(.sample)
        }
        return ActualiEntry(content)
    }
}

// MARK: - View

/// Each type draws with its own view, background and link.
struct ActualiWidgetView: View {
    let entry: ActualiEntry

    var body: some View {
        switch entry.content {
        case .signature(let entry, let theme): SignatureWidgetView(entry: entry, variant: theme)
        case .accountBalances(let entry): AccountBalanceWidgetView(entry: entry)
        case .categoryBalances(let entry): CategoryBalanceWidgetView(entry: entry)
        case .netWorth(let entry): NetWorthWidgetView(entry: entry)
        case .toBeBudgeted(let entry): ToBeBudgetedWidgetView(entry: entry)
        case .upcomingBills(let entry): UpcomingBillsWidgetView(entry: entry)
        case .monthlySpending(let entry): SpendingSummaryWidgetView(entry: entry)
        case .recentTransactions(let entry): RecentTransactionsWidgetView(entry: entry)
        case .topSpending(let entry): TopSpendingWidgetView(entry: entry)
        case .dailyBurnRate(let entry): DailyBurnRateWidgetView(entry: entry)
        case .spendingVsLastMonth(let entry): SpendingComparisonWidgetView(entry: entry)
        case .largestTransactions(let entry): LargestTransactionsWidgetView(entry: entry)
        case .overspentAlerts(let entry): OverspentAlertsWidgetView(entry: entry)
        }
    }
}
