import Foundation
import WidgetKit

extension BudgetStore {
    /// Writes the category-balance snapshot to the app group container and
    /// asks WidgetKit to redraw. Called after every data refresh and when a
    /// setting the widgets show flips: amount formatting, goal templates and
    /// the progress bar options. No-op until a budget month is loaded, or
    /// when the build's provisioning lacks the app group.
    func publishWidgetSnapshot() {
        guard !isPublishingReload, let store = widgetSnapshotStore,
              let month = widgetBudgetMonth else { return }
        let previous = lastWidgetSnapshot.flatMap { $0.url == store.fileURL ? $0.snapshot : nil }
        let snapshot = WidgetSnapshot.make(
            from: month.categoryBudgets.map(categoryForProgress),
            month: month.month,
            balancesHidden: hideBalances,
            generatedAt: Date(),
            format: displayBalance,
            formatWholeUnits: displayBalanceWholeUnits,
            accounts: accounts,
            budgetMonth: month,
            budgetMonths: budgetMonths,
            spendingMonths: spendingMonths,
            schedules: schedules,
            scheduleStatuses: scheduleStatuses,
            payees: payees,
            transactions: transactions,
            monthToDateSpending: widgetMonthToDateSpending,
            goalsEnabled: goalTemplatesEnabled,
            progressBarsInverted: showInverseBudgetProgressBars,
            hiddenProgressCategoryIds: hiddenBudgetProgressCategoryIDs,
            categoryStatusColors: customCategoryStatusColors,
            amountFormat: WidgetAmountFormat(
                currencyCode: currencyCode, numberFormat: numberFormat.rawValue,
                hideDecimalPlaces: hideDecimalPlaces, narrowSymbol: useNarrowCurrencySymbol
            )
        )
        // Keep the footer's refresh time current without reloading unchanged balances.
        var comparable = snapshot
        comparable.generatedAt = previous?.generatedAt ?? .distantPast
        let contentChanged = comparable != previous
        do {
            try store.write(snapshot)
            lastWidgetSnapshot = (store.fileURL, snapshot)
            if contentChanged {
                WidgetCenter.shared.reloadAllTimelines()
            }
        } catch {
            // Leave the last successful snapshot intact and retry next refresh.
        }
    }

    /// Removes the snapshot so a disconnected device's widget shows the
    /// empty state instead of the departed budget's balances.
    func clearWidgetSnapshot() {
        lastWidgetSnapshot = nil
        guard let store = widgetSnapshotStore else { return }
        store.clear()
        WidgetCenter.shared.reloadAllTimelines()
    }
}

/// Net spending per category (negative = spending) for this month and last,
/// each from its 1st through today's day number, so Spending vs Last Month
/// compares like for like. A category with no transactions in its window has
/// no key; an empty lastMonth means nothing to compare.
struct MonthToDateSpending: Equatable {
    var thisMonth: [String: Int]
    var lastMonth: [String: Int]
    /// The budget month's total so far, when it starts on another day than thisMonth.
    var budgetMonth: Int?
}

extension WidgetSnapshot {
    /// Bridges the app's budget model to the widget snapshot. Formatting is
    /// injected so the mapping stays a pure function of its inputs. Sorted
    /// the way the Budget tab sorts — fetchBudgetMonth gives no order
    /// guarantee, and the widget's unconfigured fallback shows the first
    /// few categories.
    static func make(
        from budgets: [CategoryBudget],
        month: String,
        balancesHidden: Bool,
        generatedAt: Date,
        format: (Int) -> String,
        formatWholeUnits: ((Int) -> String)? = nil,
        accounts: [Account] = [],
        budgetMonth: BudgetMonth? = nil,
        budgetMonths: BudgetMonths = .calendar,
        spendingMonths: BudgetMonths? = nil,
        schedules: [ScheduleSummary] = [],
        scheduleStatuses: [String: ScheduleStatus] = [:],
        payees: [Payee] = [],
        transactions: [Transaction] = [],
        monthToDateSpending: MonthToDateSpending? = nil,
        goalsEnabled: Bool = false,
        progressBarsInverted: Bool = false,
        hiddenProgressCategoryIds: Set<String> = [],
        categoryStatusColors: [String: CategoryStatusDotColorComponents] = [:],
        locale: Locale = .autoupdatingCurrent,
        amountFormat: WidgetAmountFormat? = nil
    ) -> WidgetSnapshot {
        let comparison = monthToDateSpending.flatMap { $0.lastMonth.isEmpty ? nil : $0 }
        let hideDecimalPlaces = amountFormat?.hideDecimalPlaces ?? false
        let sortedCategories = budgets
            .sorted { ($0.groupSortOrder, $0.categorySortOrder) < ($1.groupSortOrder, $1.categorySortOrder) }
            .map {
                // Spending vs Last Month's movers, signed like spendingDifference;
                // a category quiet in either window compares against nothing spent.
                let id = $0.categoryId
                let difference = comparison.map { $0.lastMonth[id, default: 0] - $0.thisMonth[id, default: 0] }
                let amountState = goalsEnabled
                    ? $0.balancePillState(hidingDecimalPlaces: hideDecimalPlaces)
                    : $0.progressState(hidingDecimalPlaces: hideDecimalPlaces)
                let progressState = $0.statusState(hidingDecimalPlaces: hideDecimalPlaces)
                return WidgetCategoryBalance(
                    id: $0.categoryId,
                    name: $0.categoryName,
                    available: $0.available,
                    formattedAvailable: format($0.available),
                    budgeted: $0.budgeted,
                    spent: balancesHidden ? 0 : $0.spent,
                    formattedSpent: format(-$0.spent),
                    formattedBudgeted: format($0.budgeted),
                    spendingDifference: balancesHidden ? difference.map { _ in 0 } : difference,
                    formattedSpendingDifference: difference.map(format),
                    amountTone: balanceTone($0, goalsEnabled: goalsEnabled, hideDecimalPlaces: hideDecimalPlaces),
                    amountColor: balancesHidden ? nil : categoryStatusColors[amountState.rawValue],
                    // The Budget row's own bar (CategoryProgressBar), where it
                    // shows one; none with balances hidden.
                    progress: !balancesHidden && $0.showsProgressBar(hiding: hiddenProgressCategoryIds)
                        ? WidgetCategoryProgress(
                            fill: $0.progressFraction(inverted: progressBarsInverted),
                            state: progressState,
                            accessibilityLabel: $0.progressAccessibilityLabel(
                                locale: locale,
                                hidingDecimalPlaces: hideDecimalPlaces
                            )
                        )
                        : nil,
                    groupId: $0.groupId,
                    groupName: $0.groupName
                )
            }

        let openAccounts = accounts.filter { !$0.closed }
        let widgetAccounts = openAccounts
            .sorted { $0.sortOrder < $1.sortOrder }
            .map {
                WidgetAccountBalance(
                    id: $0.id,
                    name: $0.name,
                    balance: $0.balance,
                    formattedBalance: format($0.balance),
                    type: $0.type.rawValue,
                    offBudget: $0.offBudget
                )
            }

        let netWorth = openAccounts.reduce(0) { $0 + $1.balance }

        let payeeMap = Dictionary(payees.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        let activeAccountIds = Set(openAccounts.map(\.id))
        let today = Calendar.current.dateComponents([.year, .month, .day], from: generatedAt)
        let todayKey = (today.year ?? 0) * 10000 + (today.month ?? 0) * 100 + (today.day ?? 0)
        let billItems = Self.buildUpcomingBills(
            throughDay: budgetMonths.dates(in: budgetMonths.month(of: todayKey)).upperBound,
            schedules: schedules,
            statuses: scheduleStatuses,
            activeAccountIds: activeAccountIds,
            payeeMap: payeeMap,
            format: format
        )

        var snapshot = WidgetSnapshot(
            month: month,
            generatedAt: generatedAt,
            balancesHidden: balancesHidden,
            categories: sortedCategories
        )
        if !budgetMonths.isCalendar, let period = budgetMonths.period(month) {
            snapshot.monthDates = WidgetMonthDates(first: period.lowerBound.yyyymmdd, last: period.upperBound.yyyymmdd)
        }
        // Spending widgets without a budgeted amount start their month where the reports do.
        let spendingMonths = spendingMonths ?? budgetMonths
        let spendingMonth = spendingMonths.month(of: todayKey)
        if spendingMonths != budgetMonths {
            let dates = spendingMonths.dates(in: spendingMonth)
            snapshot.spendingMonthDates = WidgetMonthDates(first: dates.lowerBound, last: dates.upperBound)
            snapshot.formattedSpendingMonthTotal = monthToDateSpending.map { format(-$0.thisMonth.values.reduce(0, +)) }
        }
        snapshot.progressBarsInverted = progressBarsInverted
        snapshot.categoryStatusColors = categoryStatusColors
        snapshot.accounts = widgetAccounts
        snapshot.netWorth = netWorth
        snapshot.formattedNetWorth = format(netWorth)
        snapshot.toBudget = budgetMonth?.toBudget
        snapshot.formattedToBudget = budgetMonth?.toBudget.map { format($0) }
        snapshot.totalBudgeted = budgetMonth?.totalBudgeted
        snapshot.formattedTotalBudgeted = budgetMonth.map { format($0.totalBudgeted) }
        if let formatWholeUnits {
            snapshot.formattedTotalBudgetedWholeUnits = budgetMonth.map { formatWholeUnits($0.totalBudgeted) }
        }
        snapshot.totalSpent = budgetMonth?.totalSpent
        snapshot.formattedTotalSpent = budgetMonth.map { format($0.totalSpent) }
        snapshot.formattedTotalSpending = budgetMonth.map { format(-$0.totalSpent) }
        snapshot.formattedTotalIncome = budgetMonth.map { format($0.totalIncome) }
        snapshot.upcomingBills = Array(billItems.prefix(WidgetRowLimits.fitted))
        if billItems.count > WidgetRowLimits.fitted {
            snapshot.additionalBills = Array(billItems.dropFirst(WidgetRowLimits.fitted))
        }
        snapshot.amountFormat = amountFormat
        snapshot.payday = Self.nextPayday(
            schedules: schedules, statuses: scheduleStatuses, activeAccountIds: activeAccountIds,
            transferPartners: Dictionary(
                payees.compactMap { payee in payee.transferAccountId.map { (payee.id, $0) } },
                uniquingKeysWith: { first, _ in first }
            ),
            offBudgetAccountIds: Set(accounts.filter(\.offBudget).map(\.id)),
            onOrAfter: todayKey
        )
        snapshot.netWorthChangeThisMonth = Self.netWorthChange(
            transactions, accountIds: activeAccountIds, month: month, budgetMonths: budgetMonths
        )
        snapshot.addTransactions(
            transactions,
            accounts: accounts,
            hiddenCategoryIds: Set(budgetMonth.map { $0.hiddenCategoryBudgets.map(\.categoryId) + $0.hiddenIncomeCategories.map(\.categoryId) } ?? []),
            through: todayKey,
            monthDates: spendingMonths == budgetMonths ? budgetMonths.dates(in: BudgetMonthMath.monthInt(month)) : spendingMonths.dates(in: spendingMonth),
            format: format
        )
        if let comparison {
            snapshot.addMonthComparison(comparison, format: format)
        }
        if let budgetMonth {
            // The month-to-date read leaves out transactions dated later this
            // month; without it (a failed read) the whole month stands in.
            snapshot.addDailyRates(
                budgetMonth,
                budgetMonths: budgetMonths,
                spentToDate: monthToDateSpending.map { $0.budgetMonth ?? $0.thisMonth.values.reduce(0, +) } ?? budgetMonth.totalSpent,
                now: generatedAt,
                format: format
            )
        }
        return snapshot
    }

    /// `format` already masks when balances are hidden; the raw cents are
    /// zeroed as well so nothing leaks through the unformatted fields. Hidden
    /// categories' names are blanked whatever the mask, matching the
    /// category rows, which leave hidden categories out entirely. Both lists
    /// stop at `through` (today, YYYYMMDD): a post-dated bill hasn't happened
    /// yet, as the month-to-date figures already treat it.
    private mutating func addTransactions(
        _ transactions: [Transaction],
        accounts: [Account],
        hiddenCategoryIds: Set<String>,
        through: Int,
        monthDates: ClosedRange<Int>,
        format: (Int) -> String
    ) {
        let hidden = balancesHidden
        let row = { (transaction: Transaction) in
            WidgetTransaction(
                id: transaction.id,
                payeeName: transaction.payeeName,
                categoryName: transaction.categoryId.map(hiddenCategoryIds.contains) == true
                    ? nil : transaction.categoryName,
                amount: hidden ? 0 : transaction.amount,
                formattedAmount: format(transaction.amount),
                date: transaction.date
            )
        }
        // ponytail: reads BudgetStore.transactions, the newest 500-row page
        // across all accounts. A month with more rows than that ranks only
        // its newest 500; a dedicated month query is the upgrade path.
        let newestFirst = { (a: Transaction, b: Transaction) in
            (a.date, a.sortOrder ?? 0) > (b.date, b.sortOrder ?? 0)
        }
        let happened = transactions.filter { $0.date <= through }
        recentTransactions = happened
            .sorted(by: newestFirst)
            .prefix(WidgetRowLimits.fitted)
            .map(row)
        let offBudgetIds = Set(accounts.filter(\.offBudget).map(\.id))
        // Hidden balances pick and order by date: ranking by amount, even
        // under masked amounts, would still reveal which purchases were biggest.
        largestTransactions = happened
            .filter {
                $0.amount < 0 && monthDates.contains($0.date)
                    && $0.transferAcct == nil && !offBudgetIds.contains($0.accountId)
            }
            .sorted(by: hidden ? newestFirst : { ($0.amount, -$0.date) < ($1.amount, -$1.date) })
            .prefix(WidgetRowLimits.fitted)
            .map(row)
    }

    /// Spending is compared as a positive amount (-spent). This month to date
    /// against last month through the same day (BudgetStore.monthToDateSpending),
    /// summed across categories. Not totalSpent: that counts the whole month,
    /// so a transaction dated later this month would have no match last month.
    private mutating func addMonthComparison(_ spending: MonthToDateSpending, format: (Int) -> String) {
        let lastSpending = -spending.lastMonth.values.reduce(0, +)
        let thisSpending = -spending.thisMonth.values.reduce(0, +)
        let difference = thisSpending - lastSpending
        if balancesHidden {
            // format masks every amount when hidden, so format(0) is the mask
            // text without reaching for BudgetStore's main-actor constant.
            spendingDifference = 0
            formattedSpendingPercentChange = format(0)
        } else {
            spendingDifference = difference
            let percentChange = lastSpending > 0 ? Double(difference) / Double(lastSpending) : nil
            formattedSpendingPercentChange = percentChange?.formatted(
                .percent.precision(.fractionLength(0)).sign(strategy: .always(includingZero: false))
            )
        }
        formattedTotalSpendingToDate = format(thisSpending)
        formattedTotalSpendingLastMonth = format(lastSpending)
        formattedSpendingDifference = format(difference)
    }

    /// Only for the budget month `now` falls in; a stale month has no
    /// meaningful "today". Integer division rounds both rates down. The pace
    /// (average, projection) runs on `spentToDate`, so a bill dated later
    /// this month can't inflate it; the safe rate keeps totalSpent, because
    /// money already committed this month isn't free to spend.
    private mutating func addDailyRates(
        _ budgetMonth: BudgetMonth,
        budgetMonths: BudgetMonths,
        spentToDate: Int,
        now: Date,
        format: (Int) -> String
    ) {
        let today = DayDate.today(now: now)
        guard isForMonth(containing: now), let period = budgetMonths.period(month) else { return }
        let daysInMonth = period.lowerBound.days(until: period.upperBound) + 1
        let elapsed = period.lowerBound.days(until: today) + 1
        let remaining = daysInMonth - elapsed + 1
        daysElapsed = elapsed
        daysRemaining = remaining
        let average = max(-spentToDate, 0) / elapsed
        let safe = budgetMonth.totalBudgeted > 0
            ? max(budgetMonth.totalBudgeted + budgetMonth.totalSpent, 0) / remaining
            : nil
        formattedAverageSpendPerDay = format(average)
        formattedSafeDailyRate = balancesHidden ? format(0) : safe.map(format)
        // From the unrounded spend, so the projection doesn't multiply the
        // average's rounding by the month's length.
        formattedProjectedSpending = format(max(-spentToDate, 0) * daysInMonth / elapsed)
        formattedAverageSpendPerWeek = format(average * 7)
        formattedSafeWeeklyRate = balancesHidden ? format(0) : safe.map { format($0 * 7) }
    }

    /// Extracts the next upcoming bills from schedules. Keeps it simple:
    /// non-completed, non-paid schedules for open accounts with a nextDate,
    /// sorted by date. Keep outflows through month end beyond the display
    /// limit so Signature can account for every outstanding bill.
    private static func buildUpcomingBills(
        throughDay: Int,
        schedules: [ScheduleSummary],
        statuses: [String: ScheduleStatus],
        activeAccountIds: Set<String>,
        payeeMap: [String: String],
        format: (Int) -> String
    ) -> [WidgetBillItem] {
        schedules
            .filter { isListed($0, statuses: statuses, activeAccountIds: activeAccountIds) }
            .compactMap { schedule in schedule.nextDate.map { (schedule, $0) } }
            .sorted { $0.1 < $1.1 }
            .enumerated()
            .compactMap { index, item in
                let (schedule, date) = item
                guard index < WidgetRowLimits.fitted || (date.yyyymmdd <= throughDay && schedule.postAmount < 0)
                else { return nil }
                let title = schedule.name.flatMap { $0.isEmpty ? nil : $0 }
                    ?? schedule.payeeId.flatMap { payeeMap[$0] }
                    ?? String(localized: "Scheduled")
                let status: WidgetBillItem.Status = switch statuses[schedule.id] {
                case .missed: .overdue
                case .due: .due
                default: .upcoming
                }
                return WidgetBillItem(
                    id: schedule.id,
                    title: title,
                    amount: schedule.postAmount,
                    formattedAmount: format(abs(schedule.postAmount)),
                    dueDay: date.day,
                    dueMonth: date.month,
                    dueYear: date.year,
                    status: status,
                    accountId: schedule.accountId
                )
            }
    }

    /// The schedules buildUpcomingBills lists: live, unpaid, on an open account.
    private static func isListed(
        _ schedule: ScheduleSummary, statuses: [String: ScheduleStatus], activeAccountIds: Set<String>
    ) -> Bool {
        !schedule.completed && statuses[schedule.id] != .paid
            && schedule.accountId.map(activeAccountIds.contains) == true
    }

    /// The earliest income schedule (a positive amount) due on or after
    /// `onOrAfter` (YYYYMMDD), from the same schedules the bill list uses.
    /// A missed paycheck dated earlier is not a payday still to come.
    /// A transfer's positive leg, such as a card payment seen from the card,
    /// is income only when it brings money into the budget from an off-budget
    /// account. `transferPartners` maps a transfer payee to its account.
    private static func nextPayday(
        schedules: [ScheduleSummary],
        statuses: [String: ScheduleStatus],
        activeAccountIds: Set<String>,
        transferPartners: [String: String],
        offBudgetAccountIds: Set<String>,
        onOrAfter: Int
    ) -> WidgetPayday? {
        schedules
            .filter { $0.postAmount > 0 && isListed($0, statuses: statuses, activeAccountIds: activeAccountIds) }
            .filter { schedule in
                guard let partner = schedule.payeeId.flatMap({ transferPartners[$0] }) else { return true }
                return BudgetStore.transferLegTakesCategory(
                    leg: schedule.accountId, partner: partner, offBudgetAccountIds: offBudgetAccountIds
                )
            }
            .compactMap { schedule -> WidgetPayday? in
                guard let date = schedule.nextDate, let accountId = schedule.accountId else { return nil }
                return WidgetPayday(day: date.day, month: date.month, year: date.year, accountId: accountId)
            }
            .filter { $0.dateKey >= onOrAfter }
            .min { $0.dateKey < $1.dateKey }
    }

    /// Net worth's change since the first day of `month`: every open-account
    /// transaction dated in or after it, post-dated ones included because the
    /// balances include them. `transactions` is BudgetStore's newest-first
    /// page, split parents standing in for their children, so the sum is
    /// exact only when the page reaches back past that day or holds the whole
    /// history; otherwise nil rather than a partial figure.
    static func netWorthChange(
        _ transactions: [Transaction], accountIds: Set<String>, month: String, budgetMonths: BudgetMonths = .calendar
    ) -> Int? {
        let monthInt = BudgetMonthMath.monthInt(month)
        guard monthInt > 0 else { return nil }
        let firstDay = budgetMonths.dates(in: monthInt).lowerBound
        let complete = transactions.count < BudgetDatabase.transactionPageSize
            || transactions.contains { $0.date < firstDay }
        guard complete else { return nil }
        return transactions
            .filter { $0.date >= firstDay && accountIds.contains($0.accountId) }
            .reduce(0) { $0 + $1.amount }
    }
}
