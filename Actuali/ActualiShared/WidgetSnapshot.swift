import Foundation

/// One category's remaining balance as the widget shows it. The amount is
/// pre-formatted by the app because the currency settings live in the app's
/// standard UserDefaults, out of the widget process's reach.
struct WidgetCategoryBalance: Codable, Equatable, Identifiable {
    let id: String
    let name: String
    /// In cents; carried alongside the formatted string so the widget can
    /// color overspent categories without parsing the display text.
    let available: Int
    let formattedAvailable: String
    /// Cents assigned this month; 0 marks the category as unbudgeted for the
    /// To Be Budgeted widget. nil only in snapshots written before this field
    /// existed, and counts as unknown rather than unbudgeted.
    var budgeted: Int?
    /// Net activity this month in cents (negative = spending), zeroed when
    /// balances are hidden so rankedCategories can't order by it. nil in
    /// snapshots written before it existed.
    var spent: Int?
    /// Spending as a positive amount; a net inflow shows negative.
    var formattedSpent: String?
    var formattedBudgeted: String?
    /// This month's spending minus last month's to the same day, in cents
    /// (positive = spending more), for the Spending vs Last Month movers.
    /// Zeroed when hidden, like spent; nil without last month's data.
    var spendingDifference: Int?
    var formattedSpendingDifference: String?
    /// What this Available amount signals in the Budget tab (`balanceTone`),
    /// so the widgets follow the app's rule rather than keeping their own
    /// copy. nil in snapshots written before it existed. Optional so those
    /// still decode, rather than blanking the widgets until the next refresh.
    var amountTone: CategoryBalanceTone?
    /// The user's override for the pill, which may differ from the bar's state.
    var amountColor: CategoryStatusDotColorComponents?
    /// The Budget tab's progress bar for this category. nil where its row
    /// has none of its own (nothing budgeted or spent, or the bar hidden for
    /// this category), in snapshots written before it existed, and when
    /// balances are hidden: like spentFraction's, the fill and its red would
    /// leak what the mask hides. The app's Budget Progress Bars setting
    /// doesn't count: the widget has its own switch (showsProgressBars).
    var progress: WidgetCategoryProgress?
    /// nil in snapshots written before these existed; such a category
    /// belongs to no group until the app writes a fresh snapshot.
    var groupId: String?
    var groupName: String?

    var isOverspent: Bool {
        available < 0
    }

    /// The warning glyph follows the amount's display tone. Legacy snapshots
    /// without a tone retain the original raw-balance behavior.
    func showsOverspentWarning(balancesHidden: Bool) -> Bool {
        !balancesHidden
            && (amountTone ?? CategoryBalanceTone(available: available)) == .overspent
    }
}

/// One category group as the widget's edit sheet offers it, derived from
/// the categories carrying it — the snapshot has no group list of its own.
struct WidgetCategoryGroup: Equatable, Identifiable {
    let id: String
    let name: String
}

struct WidgetCategoryGroupTotals: Equatable {
    /// Zero when balances are hidden: the app zeroes every category's
    /// spent under the mask.
    let spent: Int
    let budgeted: Int
    /// Carried, not passed per call, so no caller can unmask the figures
    /// below by handing them the wrong flag.
    let balancesHidden: Bool

    /// 0 when hidden, so the fill can't leak the ratio.
    var spentFraction: Double {
        guard !balancesHidden, budgeted > 0 else { return 0 }
        return min(Double(abs(spent)) / Double(budgeted), 1.0)
    }

    /// False when hidden, so the red tint can't leak through the mask.
    var isOverbudget: Bool {
        !balancesHidden && budgeted > 0 && abs(spent) > budgeted
    }
}

/// One account's balance as the widget shows it.
struct WidgetAccountBalance: Codable, Equatable, Identifiable {
    let id: String
    let name: String
    let balance: Int // cents
    let formattedBalance: String
    let type: String // AccountType raw value
    let offBudget: Bool
}

/// One transaction row for the widget. Amount is 0 when balances are
/// hidden, so neither the size nor an income sign leaks past the mask, and
/// categoryName is nil for a hidden category.
struct WidgetTransaction: Codable, Equatable, Identifiable {
    let id: String
    let payeeName: String?
    let categoryName: String?
    let amount: Int // cents (negative = outflow)
    let formattedAmount: String
    let date: Int // YYYYMMDD

    /// The category name's leading emoji ("🍔 Dining Out" gives "🍔"), for
    /// rows too narrow for the name; nil when the name doesn't start with
    /// one. A lone digit or "#" counts as emoji to Unicode, so a single
    /// scalar has to be emoji by default, not just able to be.
    var categoryEmoji: String? {
        guard let first = categoryName?.first, let scalar = first.unicodeScalars.first,
              scalar.properties.isEmoji,
              scalar.properties.isEmojiPresentation || first.unicodeScalars.count > 1
        else { return nil }
        return String(first)
    }

    /// What a row can show of the category beside the payee, longest first:
    /// the name with its emoji, then the emoji alone. Empty for a hidden
    /// category; just the name when it is only the emoji, since the row
    /// keys its choices by label.
    var categoryLabels: [String] {
        [categoryName, categoryEmoji == categoryName ? nil : categoryEmoji].compactMap(\.self).filter { !$0.isEmpty }
    }
}

/// One upcoming bill for the widget.
struct WidgetBillItem: Codable, Equatable, Identifiable {
    let id: String
    let title: String
    let amount: Int // cents (negative = outflow)
    let formattedAmount: String
    /// Day/month/year stored separately so the widget can format the date
    /// without needing Calendar on the app side.
    let dueDay: Int
    let dueMonth: Int
    let dueYear: Int
    let status: Status
    /// The account the schedule posts to, for the Signature widgets' "From"
    /// line and Safe to Spend. nil in snapshots written before it existed.
    var accountId: String?

    enum Status: String, Codable {
        case overdue, due, upcoming

        /// The widget design standard dots these red, and every other bill
        /// orange. `due` is ScheduleStatus.due, a bill due today.
        var isDueOrOverdue: Bool {
            self != .upcoming
        }
    }
}

/// The app's amount display settings (BudgetStore.displayBalance), so a
/// widget can format cents the way the app would.
struct WidgetAmountFormat: Codable, Equatable {
    let currencyCode: String
    /// ActualNumberFormat raw value.
    let numberFormat: String
    let hideDecimalPlaces: Bool
    /// The app's Symbol Only setting. nil in snapshots written before it
    /// was carried — the Signature widgets ignore it either way.
    var narrowSymbol: Bool?

    /// BudgetStore.displayBalance, for a sum the app didn't preformat:
    /// same mask, decimal and Symbol Only handling as the rows beside it.
    func formatted(_ cents: Int, hidden: Bool, locale: Locale) -> String {
        guard !hidden else { return SignatureMoney.mask }
        return CurrencyAmountFormat.string(
            cents: cents, currencyCode: currencyCode, narrowSymbol: narrowSymbol ?? false,
            wholeUnits: hideDecimalPlaces,
            numberFormat: ActualNumberFormat(rawValue: numberFormat) ?? .commaDot, locale: locale
        )
    }

    /// BudgetStore.displayBalanceWholeUnits, likewise.
    func formattedWholeUnits(_ cents: Int, hidden: Bool, locale: Locale) -> String {
        guard !hidden else { return SignatureMoney.mask }
        return CurrencyAmountFormat.string(
            cents: cents, currencyCode: currencyCode, narrowSymbol: narrowSymbol ?? false,
            wholeUnits: true,
            numberFormat: ActualNumberFormat(rawValue: numberFormat) ?? .commaDot, locale: locale
        )
    }
}

/// The next income schedule's date and the account it pays into.
struct WidgetPayday: Codable, Equatable {
    let day: Int
    let month: Int
    let year: Int
    let accountId: String

    /// YYYYMMDD, comparable with the bill due dates.
    var dateKey: Int {
        year * 10000 + month * 100 + day
    }
}

/// The first and last day (YYYYMMDD) of a budget month that follows the month
/// start day.
struct WidgetMonthDates: Codable, Equatable {
    let first: Int
    let last: Int
}

/// Everything the widget needs to render, written by the app after each data
/// refresh and read by the widget extension through the app group container.
/// App and widget ship as one bundle, so both always agree on this format;
/// a failed decode (nil) already covers any future format change.
struct WidgetSnapshot: Codable, Equatable {
    /// The budget month these balances describe ("2026-08"). The widget
    /// refuses to show a past month as current — see isForMonth(containing:).
    let month: String
    /// The days `month` covers; nil for a calendar month.
    var monthDates: WidgetMonthDates?
    /// The days Spending vs Last Month and Largest Transactions cover when
    /// they start with the reports' month instead of the budget's; else nil.
    var spendingMonthDates: WidgetMonthDates?
    /// Spending in those days so far, as a positive amount.
    var formattedSpendingMonthTotal: String?
    var generatedAt: Date
    /// Mirrors the app's hide-balances privacy setting. The formatted amounts
    /// arrive already masked; the widget additionally mutes overspent
    /// coloring so the sign doesn't leak through the mask.
    var balancesHidden: Bool
    var categories: [WidgetCategoryBalance]

    // MARK: - Accounts

    /// All non-closed accounts, sorted by sort order.
    var accounts: [WidgetAccountBalance]?
    /// Sum of all non-closed account balances (cents).
    var netWorth: Int?
    var formattedNetWorth: String?

    // MARK: - Budget

    /// Unallocated funds ("To Budget"). nil for tracking budgets.
    var toBudget: Int?
    var formattedToBudget: String?
    var totalBudgeted: Int?
    var formattedTotalBudgeted: String?
    /// totalBudgeted without cents, for the Monthly Spending Small caption,
    /// which truncates with them. nil in snapshots written before it existed.
    var formattedTotalBudgetedWholeUnits: String?
    /// Negative (money out), net of inflows.
    var totalSpent: Int?
    var formattedTotalSpent: String?
    /// totalSpent as a positive amount, matching the category rows'
    /// formattedSpent, for headers that sit above those rows.
    var formattedTotalSpending: String?
    var formattedTotalIncome: String?

    // MARK: - Bills

    /// Next upcoming bills, sorted by due date. Capped at
    /// WidgetRowLimits.fitted, the most a list is handed, to keep the
    /// snapshot small.
    var upcomingBills: [WidgetBillItem]?
    /// Outstanding monthly outflows beyond the upcoming list's row limit.
    var additionalBills: [WidgetBillItem]?

    // MARK: - Transactions

    /// Newest first across all accounts, capped at WidgetRowLimits.fitted.
    /// Both lists leave out
    /// transactions dated after the day the snapshot was made.
    var recentTransactions: [WidgetTransaction]?
    /// This month's on-budget outflows, largest first, capped at
    /// WidgetRowLimits.fitted; newest
    /// first instead when balances are hidden, so the list can't rank by size.
    /// Income, transfers and off-budget accounts are excluded.
    var largestTransactions: [WidgetTransaction]?

    // MARK: - Month comparison

    /// This month's spending from the 1st through today, as a positive
    /// amount. Unlike formattedTotalSpending it leaves out transactions dated
    /// later this month, which have no match on last month's side.
    var formattedTotalSpendingToDate: String?
    /// Last month's net spending from its 1st through today's day number, as
    /// a positive amount like formattedTotalSpending, so month to date
    /// compares with the same point last month. nil when last month had no
    /// spending transactions in that window.
    var formattedTotalSpendingLastMonth: String?
    /// This month's spending minus last month's, in cents; positive means
    /// spending more this month.
    var spendingDifference: Int?
    var formattedSpendingDifference: String?
    /// spendingDifference over last month's spending ("+50%"). nil when last
    /// month had no spending to divide by.
    var formattedSpendingPercentChange: String?

    // MARK: - Daily rates

    /// Days of the month so far and still to come; today counts in both, so
    /// daysRemaining is 1 on the last day, never 0.
    var daysElapsed: Int?
    var daysRemaining: Int?
    /// Spending to date over daysElapsed.
    var formattedAverageSpendPerDay: String?
    /// Remaining budget (floored at 0) over daysRemaining. nil with nothing
    /// budgeted.
    var formattedSafeDailyRate: String?
    /// The Daily Burn Rate widget's Large and Extra Large Portrait extras:
    /// the month's spending at the current pace, and both rates over a week.
    /// Formatted only, as the widget shows them and colours nothing by them.
    var formattedProjectedSpending: String?
    var formattedAverageSpendPerWeek: String?
    /// nil with nothing budgeted, like formattedSafeDailyRate.
    var formattedSafeWeeklyRate: String?

    // MARK: - Category progress bars

    /// The Budget tab's Inverse Progress Bars option; each category's
    /// `progress.fill` already follows it. nil in snapshots written before
    /// it existed.
    var progressBarsInverted: Bool?
    /// Status colors picked in the Budget view options, by
    /// CategoryProgressState raw value. nil in snapshots written before it
    /// existed.
    var categoryStatusColors: [String: CategoryStatusDotColorComponents]?

    // MARK: - Signature

    // The Signature widgets format from raw cents themselves, so each figure
    // rounds once at display (their standard's 4.5); the other widgets keep
    // reading the formatted strings above and ignore these fields.

    /// The budget's currency settings, mirrored from the app's standard
    /// UserDefaults like balancesHidden.
    var amountFormat: WidgetAmountFormat?
    /// The next income schedule on or after the snapshot day. nil when the
    /// budget schedules no income.
    var payday: WidgetPayday?
    /// Net worth now minus at the start of `month`, in cents. nil when the
    /// app's loaded transactions don't reach back to the 1st.
    var netWorthChangeThisMonth: Int?

    /// Same format as `month` (BudgetMonths.monthKey) — the two must agree or
    /// the widget would flag every snapshot as stale.
    private static let yearMonthFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM"
        return formatter
    }()

    /// Whether these balances describe the month containing `date`. False
    /// once the month rolls over without the app running — the widget
    /// shows its empty state then, rather than passing off last month's
    /// balances as current.
    func isForMonth(containing date: Date) -> Bool {
        guard let monthDates else { return month == Self.yearMonthFormatter.string(from: date) }
        return Self.contains(date, in: monthDates)
    }

    /// isForMonth for the spending widgets, whose month can start on another day.
    func isForSpendingMonth(containing date: Date) -> Bool {
        spendingMonthDates.map { Self.contains(date, in: $0) } ?? isForMonth(containing: date)
    }

    private static func contains(_ date: Date, in monthDates: WidgetMonthDates) -> Bool {
        let parts = Calendar.current.dateComponents([.year, .month, .day], from: date)
        let day = (parts.year ?? 0) * 10000 + (parts.month ?? 0) * 100 + (parts.day ?? 0)
        return day >= monthDates.first && day <= monthDates.last
    }

    /// The user's chosen categories in their chosen order, capped at what the
    /// widget family can display. An empty selection falls back to the
    /// budget's first categories so a freshly added widget isn't blank.
    func categories(matching ids: [String], limit: Int) -> [WidgetCategoryBalance] {
        guard !ids.isEmpty else { return Array(categories.prefix(limit)) }
        let byId = Dictionary(categories.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return Array(ids.compactMap { byId[$0] }.prefix(limit))
    }

    /// The budget's category groups in budget order — categories arrive
    /// sorted by group, so a group's first category fixes its place.
    var categoryGroups: [WidgetCategoryGroup] {
        var seen: Set<String> = []
        return categories.compactMap { category in
            guard let id = category.groupId, let name = category.groupName,
                  seen.insert(id).inserted else { return nil }
            return WidgetCategoryGroup(id: id, name: name)
        }
    }

    /// Unlike categories(matching:), an empty selection matches nothing:
    /// callers treat it as "no group filter" themselves.
    func categories(inGroupIds groupIds: [String], limit: Int) -> [WidgetCategoryBalance] {
        let chosen = Set(groupIds)
        return Array(categories.filter { $0.groupId.map(chosen.contains) == true }.prefix(limit))
    }

    /// False when the picked groups are gone or emptied — that selection
    /// must fall back, not render as a real zero month.
    func hasCategories(inGroupIds groupIds: [String]) -> Bool {
        let chosen = Set(groupIds)
        return categories.contains { $0.groupId.map(chosen.contains) == true }
    }

    /// Over every category in the chosen groups, not just displayed rows.
    func totals(forGroupIds groupIds: [String]) -> WidgetCategoryGroupTotals {
        let chosen = Set(groupIds)
        let selected = categories.filter { $0.groupId.map(chosen.contains) == true }
        return WidgetCategoryGroupTotals(
            spent: selected.reduce(0) { $0 + ($1.spent ?? 0) },
            budgeted: selected.reduce(0) { $0 + ($1.budgeted ?? 0) },
            balancesHidden: balancesHidden
        )
    }

    /// Categories with nothing budgeted this month, in budget order, capped
    /// at `limit`. Balance plays no part: carryover can leave money in an
    /// unbudgeted category. Every category when hidden: budgeted keeps its
    /// raw cents under the mask, so filtering on it would reveal which
    /// categories have nothing assigned.
    func unbudgetedCategories(limit: Int) -> [WidgetCategoryBalance] {
        Array(categories.filter { balancesHidden || $0.budgeted == 0 }.prefix(limit))
    }

    /// Share of the month's budget spent, capped at 1 for the Monthly
    /// Spending progress bar. 0 when hidden — the raw cents ride along under
    /// the mask, and the fill would leak the ratio — or with nothing to
    /// measure against.
    var spentFraction: Double {
        totals.spentFraction
    }

    /// False when hidden, so the red tint can't leak through the mask.
    var isOverbudget: Bool {
        totals.isOverbudget
    }

    private var totals: WidgetCategoryGroupTotals {
        WidgetCategoryGroupTotals(
            spent: totalSpent ?? 0, budgeted: totalBudgeted ?? 0, balancesHidden: balancesHidden
        )
    }

    /// Share of the month gone, today included (1 on the last day). Days
    /// carry no amount, so it stays when hidden. nil without the day counts.
    var monthProgress: Double? {
        guard let daysElapsed, let daysRemaining else { return nil }
        return Double(daysElapsed) / Double(daysElapsed + daysRemaining - 1)
    }

    /// How the widgets draw the categories' bars: the Budget tab's options.
    /// Each category carries its own bar, or none.
    var progressBarStyle: WidgetProgressBarStyle {
        WidgetProgressBarStyle(
            inverted: progressBarsInverted ?? false,
            customColors: categoryStatusColors ?? [:]
        )
    }

    enum SpendingTrend: Equatable {
        case more, less, same
    }

    /// Which way spending moved against the same point last month. nil
    /// without last month's data, and when hidden: the zeroed difference
    /// would read as "same", and an arrow or red would leak the direction.
    var spendingTrend: SpendingTrend? {
        trend(spendingDifference)
    }

    /// One mover's direction, nil on the same terms as spendingTrend.
    func spendingTrend(of category: WidgetCategoryBalance) -> SpendingTrend? {
        trend(category.spendingDifference)
    }

    private func trend(_ difference: Int?) -> SpendingTrend? {
        guard !balancesHidden, let difference else { return nil }
        if difference > 0 {
            return .more
        }
        return difference < 0 ? .less : .same
    }

    /// The Spending vs Last Month widget's category movers: the biggest
    /// change either way first, ties in budget order, capped at `limit`.
    /// Unchanged categories drop out, but not when hidden: the difference is
    /// zeroed there, so every category stays in budget order and neither
    /// the ranking nor the filtering reveals which moved. Empty without last
    /// month's data.
    func categoryMovers(limit: Int) -> [WidgetCategoryBalance] {
        let movers = categories.enumerated()
            .compactMap { index, category in category.spendingDifference.map { (change: abs($0), index: index, category: category) } }
            .filter { balancesHidden || $0.change != 0 }
            .sorted { (-$0.change, $0.index) < (-$1.change, $1.index) }
        return Array(movers.prefix(limit).map(\.category))
    }

    /// Every category by spending this month, most spent first. Ties (and
    /// every row when hidden, where spent is 0) keep budget order. Empty for
    /// snapshots written before spent existed.
    private var categoriesBySpending: [WidgetCategoryBalance] {
        categories.enumerated()
            .compactMap { index, category in category.spent.map { (spent: $0, index: index, category: category) } }
            .sorted { ($0.spent, $0.index) < ($1.spent, $1.index) }
            .map(\.category)
    }

    /// categoriesBySpending capped at WidgetRowLimits.fitted, the most any
    /// widget is handed.
    var rankedCategories: [WidgetCategoryBalance] {
        Array(categoriesBySpending.prefix(WidgetRowLimits.fitted))
    }

    /// The Top Spending widget's rows, capped at `limit`. Categories with no
    /// spending or a net inflow drop out, so a quiet month shows the empty
    /// state rather than a $0 "top" category. Not when hidden: spent is
    /// zeroed there, and filtering would blank the widget.
    func topSpendingCategories(limit: Int) -> [WidgetCategoryBalance] {
        let spenders = balancesHidden ? rankedCategories : rankedCategories.filter { ($0.spent ?? 0) < 0 }
        return Array(spenders.prefix(limit))
    }

    /// The Overspent Alerts widget's rows, most spent first. Uncapped, so an
    /// overspent category outside the top spenders (say, one overspent by
    /// carryover alone) still shows and Small's count matches the Budget
    /// tab's. When hidden, rankedCategories in budget order instead: available
    /// keeps its raw cents under the mask, so filtering on it would reveal
    /// which categories are overspent.
    var overspentCategories: [WidgetCategoryBalance] {
        balancesHidden ? rankedCategories : categoriesBySpending.filter(\.isOverspent)
    }

    /// The next bills by due date, capped at `limit`; empty for snapshots
    /// written before bills existed.
    func nextBills(limit: Int) -> [WidgetBillItem] {
        Array((upcomingBills ?? []).prefix(limit))
    }

    /// The newest transactions, capped at `limit`; empty for snapshots
    /// written before transactions existed.
    func latestTransactions(limit: Int) -> [WidgetTransaction] {
        Array((recentTransactions ?? []).prefix(limit))
    }

    /// This month's biggest purchases, capped at `limit` — newest instead
    /// when hidden (see largestTransactions); empty for snapshots written
    /// before transactions existed.
    func largestTransactions(limit: Int) -> [WidgetTransaction] {
        Array((largestTransactions ?? []).prefix(limit))
    }

    /// The user's chosen accounts in their chosen order, capped at `limit`.
    /// An empty selection falls back to on-budget accounts.
    func accounts(matching ids: [String], limit: Int) -> [WidgetAccountBalance] {
        guard let accounts else { return [] }
        guard !ids.isEmpty else {
            return Array(accounts.filter { !$0.offBudget }.prefix(limit))
        }
        let byId = Dictionary(accounts.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return Array(ids.compactMap { byId[$0] }.prefix(limit))
    }
}
