import Foundation

// Insights: ready-made reports worked out on the device from data that already
// syncs (transactions, the month's budget, accounts and schedules). Nothing here
// reads or writes Actual's dashboard tables, so it works on any server version
// and needs no setup. A port of Actua's Insights, so both apps give the same
// answers for the same budget.
//
// Amounts are integer cents. "Spent" is spending net of refunds in expense
// categories; "income" is money in income categories plus uncategorized money
// in. A transfer counts only when it leaves the accounts in scope with a
// category (a categorized payment into an off-budget account, say).

enum InsightsPeriod: String, CaseIterable, Identifiable, Sendable {
    case thisMonth, lastThreeMonths, yearToDate

    var id: Self {
        self
    }

    var months: Int {
        switch self {
        case .thisMonth: 1
        case .lastThreeMonths: 3
        case .yearToDate: 12
        }
    }

    /// The period up to and including `today`, in months that start where
    /// the month start setting says.
    func range(today: DayDate, rule: MonthStartRule = .calendarMonth) -> ClosedRange<DayDate> {
        switch self {
        case .thisMonth: InsightsMonths(rule: rule).period(0, from: today).lowerBound...today
        case .lastThreeMonths: InsightsMonths(rule: rule).period(-2, from: today).lowerBound...today
        case .yearToDate: DayDate(year: today.year, month: 1, day: 1)...today
        }
    }

    /// The same span one period earlier: last month to the same day, the three
    /// months before, or last year to date.
    func previous(today: DayDate, rule: MonthStartRule = .calendarMonth) -> ClosedRange<DayDate> {
        let current = range(today: today, rule: rule)
        guard self != .yearToDate else {
            return current.lowerBound.adding(months: -12)...current.upperBound.adding(months: -12)
        }
        // As far into its month as today is into this one, or that month's end.
        let months = InsightsMonths(rule: rule)
        let start = months.period(0, from: today).lowerBound
        let last = months.period(-self.months, from: today)
        let end = min(last.lowerBound.adding(days: start.days(until: today)), last.upperBound)
        return months.period(1 - 2 * self.months, from: today).lowerBound...end
    }
}

/// Months as the month start setting draws them: a month can run from the
/// 25th to the 24th, say, and is named after the month it starts in.
struct InsightsMonths: Sendable {
    let rule: MonthStartRule

    /// The month `offset` months from the one holding `day`.
    func period(_ offset: Int, from day: DayDate) -> ClosedRange<DayDate> {
        let (start, end) = rule.range(relativeTo: day.utcDate, first: offset, last: offset)
        return DayDate(utc: start)...DayDate(utc: end)
    }

    /// The first of the calendar month that names that month, for charts.
    func name(_ offset: Int, from day: DayDate) -> DayDate {
        let anchor = DayDate(utc: rule.anchor(containing: day.utcDate))
        return DayDate(year: anchor.year, month: anchor.month, day: 1).adding(months: offset)
    }
}

extension DayDate {
    /// The UTC day of a date from `MonthStartRule`, which works in UTC.
    init(utc date: Date) {
        let parts = MonthStartRule.calendar.dateComponents([.year, .month, .day], from: date)
        self.init(year: parts.year!, month: parts.month!, day: parts.day!)
    }
}

enum InsightsGroupBy: String, CaseIterable, Identifiable, Sendable {
    case category, group, payee, tag, account

    var id: Self {
        self
    }
}

/// A schedule's occurrences still to come, already resolved to dates.
struct InsightsSchedule: Sendable, Equatable {
    let id: String
    let accountId: String
    let transferAccountId: String?
    let amount: Int
    var dates: [DayDate]
}

struct InsightsData: Sendable {
    var transactions: [Transaction] = []
    var accounts: [Account] = []
    var categories: [Category] = []
    var groupNames: [String: String] = [:]
    /// The current month's expense categories as the budget stores them.
    var budget: [CategoryBudget] = []
    var schedules: [InsightsSchedule] = []
    var today = DayDate.today()
    var monthStartRule = MonthStartRule.calendarMonth
    /// The days the month of `budget` covers.
    var budgetMonths = BudgetMonths.calendar

    /// The budget month under way.
    var budgetPeriod: ClosedRange<DayDate> {
        budgetMonths.period(budgetMonths.monthKey(of: today.yyyymmdd)) ?? today.monthStart...today.monthEnd
    }
}

struct InsightsCashFlow: Equatable, Sendable {
    var income = 0
    var spent = 0

    var net: Int {
        income - spent
    }

    /// Share of income kept, or nil without income.
    var savingsRate: Double? {
        income > 0 ? Double(net) / Double(income) : nil
    }
}

struct InsightsMonthFlow: Equatable, Sendable, Identifiable {
    let month: DayDate
    let flow: InsightsCashFlow

    var id: DayDate {
        month
    }
}

/// One budgeted category's month. `transactions` counts this month's spending
/// in it: a category paid in a few lump sums (rent, a loan) is a bill, so its
/// pace isn't projected from the month's daily rate.
struct InsightsPaceLine: Equatable, Sendable, Identifiable {
    static let everydayTransactions = 3

    let categoryId: String
    let name: String
    let spent: Int
    let budgeted: Int
    let transactions: Int
    /// What's left to spend, carryover included: negative when overspent.
    let available: Int

    var id: String {
        categoryId
    }

    /// What everyday spending needs added to last the month at its pace so
    /// far, or 0. Overspent categories are covered (`available`) instead.
    func topUp(dayOfMonth: Int, daysInMonth: Int) -> Int {
        guard isEveryday, available >= 0, spent > 0, dayOfMonth > 0 else { return 0 }
        let stillToSpend = spent * daysInMonth / dayOfMonth - spent
        return max(stillToSpend - available, 0)
    }

    var ratio: Double {
        budgeted > 0 ? Double(spent) / Double(budgeted) : 0
    }

    /// What there was to spend, carryover included, so being over agrees with
    /// the balance on the Budget tab.
    var funds: Int {
        spent + available
    }

    var isOver: Bool {
        available < 0
    }

    var isEveryday: Bool {
        transactions >= Self.everydayTransactions
    }
}

enum Insight: Equatable, Sendable {
    /// At this month's rate the category's money runs out on `date`, `over`
    /// cents short by month end.
    case onPaceToOverspend(categoryId: String, name: String, date: DayDate, over: Int)
    case overspent(categoryId: String, name: String, over: Int)
    /// Schedules due in the next 7 days and the money they move out (positive).
    case schedulesDue(count: Int, out: Int)
    /// The category whose spending rose the most against the previous period.
    case spendingUp(name: String, delta: Int)

    /// The budget category a highlight is about, when it's one.
    var categoryId: String? {
        switch self {
        case .onPaceToOverspend(let id, _, _, _), .overspent(let id, _, _): id
        default: nil
        }
    }
}

struct InsightsOverview: Equatable, Sendable {
    let cashFlow: InsightsCashFlow
    let previousCashFlow: InsightsCashFlow
    let months: [InsightsMonthFlow]
    let dailyAverage: Int
    let previousDailyAverage: Int
    let dayOfMonth: Int
    let daysInMonth: Int
    let pace: [InsightsPaceLine]
    let insights: [Insight]
}

struct InsightsSlice: Equatable, Sendable, Identifiable {
    let id: String
    let name: String
    let amount: Int
    let share: Double
    let transactionIds: [String]
}

struct InsightsSliceChange: Equatable, Sendable, Identifiable {
    let id: String
    let name: String
    let current: Int
    let previous: Int

    var delta: Int {
        current - previous
    }
}

struct InsightsSpending: Equatable, Sendable {
    let total: Int
    let slices: [InsightsSlice]
    let changes: [InsightsSliceChange]
}

struct InsightsTrend: Equatable, Sendable {
    let months: [InsightsMonthValue]

    var average: Int {
        months.isEmpty ? 0 : months.reduce(0) { $0 + $1.amount } / months.count
    }
}

struct InsightsDay: Equatable, Sendable, Identifiable {
    let date: DayDate
    /// Spending, net of refunds: what shades the day.
    let amount: Int
    var income = 0
    /// Every income and spending transaction that day.
    let transactionIds: [String]

    var id: DayDate {
        date
    }
}

struct InsightsAccountBalance: Equatable, Sendable, Identifiable {
    let id: String
    let name: String
    let balance: Int
    let offBudget: Bool
}

struct InsightsNetWorth: Equatable, Sendable {
    let total: Int
    let quarterChange: Int
    let months: [InsightsMonthValue]
    let assets: Int
    let debts: Int
    let accounts: [InsightsAccountBalance]
}

struct InsightsMonthValue: Equatable, Sendable, Identifiable {
    let month: DayDate
    let amount: Int

    var id: DayDate {
        month
    }
}

/// Accounts holding money, folded as the Accounts tab groups them.
struct InsightsAccountGroup: Identifiable, Equatable {
    let id: String
    let name: String
    let accounts: [InsightsAccountBalance]

    var total: Int {
        accounts.reduce(0) { $0 + $1.balance }
    }

    /// The Accounts tab's groups when any account is in one, otherwise on and
    /// off budget. Accounts at zero are left out; the largest groups lead.
    static func grouping(
        _ balances: [InsightsAccountBalance], accounts: [Account], groups: [AccountGroup],
        names: (other: String, onBudget: String, offBudget: String)
    ) -> [Self] {
        let held = balances.filter { $0.balance != 0 }
        let groupIds = Set(groups.filter { !$0.tombstone }.map(\.id))
        let groupOf = Dictionary(accounts.compactMap { account in
            account.groupId.flatMap { groupIds.contains($0) ? (account.id, $0) : nil }
        }, uniquingKeysWith: { first, _ in first })
        var out: [Self]
        if held.contains(where: { groupOf[$0.id] != nil }) {
            out = groups.filter { groupIds.contains($0.id) }.map { group in
                Self(id: group.id, name: group.name, accounts: held.filter { groupOf[$0.id] == group.id })
            }
            out.append(Self(id: "other", name: names.other, accounts: held.filter { groupOf[$0.id] == nil }))
        } else {
            out = [
                Self(id: "on", name: names.onBudget, accounts: held.filter { !$0.offBudget }),
                Self(id: "off", name: names.offBudget, accounts: held.filter(\.offBudget)),
            ]
        }
        return out.filter { !$0.accounts.isEmpty }.sorted { abs($0.total) > abs($1.total) }
    }
}

struct InsightsForecast: Equatable, Sendable {
    let date: DayDate
    let start: Int
    let end: Int
    let low: Int
}

struct InsightsEngine: Sendable {
    static let uncategorized = "uncategorized"
    static let noPayee = "no-payee"
    static let untagged = "untagged"
    static let maxInsights = 4

    private enum Kind { case income, expense }

    private let data: InsightsData
    let today: DayDate
    let months: InsightsMonths
    private let categories: [String: Category]
    private let accountNames: [String: String]
    /// The accounts a report is narrowed to, or nil for the usual ones.
    private let chosen: Set<String>?
    /// Accounts in scope: the chosen ones, or every on-budget account.
    private let scope: Set<String>
    private let schedules: [InsightsSchedule]
    private let classified: [(transaction: Transaction, kind: Kind)]

    /// `accountIds` and `categoryIds` narrow the reports; empty means no
    /// narrowing. Balances and budget pace ignore the categories.
    init(data: InsightsData, accountIds: [String] = [], categoryIds: [String] = []) {
        self.data = data
        today = data.today
        months = InsightsMonths(rule: data.monthStartRule)
        categories = Dictionary(data.categories.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        accountNames = Dictionary(data.accounts.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        chosen = accountIds.isEmpty ? nil : Set(accountIds)
        let scope = chosen ?? Set(data.accounts.filter { !$0.offBudget }.map(\.id))
        self.scope = scope
        // An occurrence entered ahead of its day is already in the balances,
        // so it isn't still to come (as in `BalanceForecastEngine`).
        var posted: [String: Set<Int>] = [:]
        for transaction in data.transactions {
            if let id = transaction.schedule {
                posted[id, default: []].insert(transaction.date)
            }
        }
        schedules = data.schedules.map { schedule in
            guard let entered = posted[schedule.id] else { return schedule }
            var schedule = schedule
            schedule.dates.removeAll { entered.contains($0.yyyymmdd) }
            return schedule
        }
        let categories = categories
        let onlyCategories = categoryIds.isEmpty ? nil : Set(categoryIds)
        classified = data.transactions.compactMap { transaction in
            if let onlyCategories, !onlyCategories.contains(transaction.categoryId ?? "") {
                return nil
            }
            return Self.kind(of: transaction, scope: scope, categories: categories).map { (transaction, $0) }
        }
    }

    /// The same budget through a saved report's accounts and categories.
    func narrowed(accountIds: [String], categoryIds: [String]) -> InsightsEngine {
        accountIds.isEmpty && categoryIds.isEmpty ? self
            : InsightsEngine(data: data, accountIds: accountIds, categoryIds: categoryIds)
    }

    private static func kind(of t: Transaction, scope: Set<String>, categories: [String: Category]) -> Kind? {
        if t.startingBalanceFlag || t.tombstone || t.isParent || !scope.contains(t.accountId) {
            return nil
        }
        if let other = t.transferAcct, t.categoryId == nil || scope.contains(other) {
            return nil
        }
        if let id = t.categoryId, categories[id]?.isIncome == true {
            return .income
        }
        return t.categoryId == nil && t.amount > 0 ? .income : .expense
    }

    private func rows(_ range: ClosedRange<DayDate>) -> some Sequence<(transaction: Transaction, kind: Kind)> {
        let ymd = range.lowerBound.yyyymmdd...range.upperBound.yyyymmdd
        return classified.lazy.filter { ymd.contains($0.transaction.date) }
    }

    func cashFlow(_ range: ClosedRange<DayDate>) -> InsightsCashFlow {
        rows(range).reduce(into: InsightsCashFlow()) { flow, row in
            if row.kind == .income {
                flow.income += row.transaction.amount
            } else {
                flow.spent -= row.transaction.amount
            }
        }
    }

    func monthFlows(count: Int) -> [InsightsMonthFlow] {
        (0..<count).reversed().map { back in
            InsightsMonthFlow(month: months.name(-back, from: today), flow: cashFlow(months.period(-back, from: today)))
        }
    }

    func overview(_ period: InsightsPeriod) -> InsightsOverview {
        let range = period.range(today: today, rule: data.monthStartRule)
        let previous = period.previous(today: today, rule: data.monthStartRule)
        let flow = cashFlow(range)
        let previousFlow = cashFlow(previous)
        let budgetPeriod = data.budgetPeriod
        let monthYmd = budgetPeriod.lowerBound.yyyymmdd...budgetPeriod.upperBound.yyyymmdd
        var counts: [String?: Int] = [:]
        for row in classified where row.kind == .expense && row.transaction.amount < 0 && monthYmd.contains(row.transaction.date) {
            counts[row.transaction.categoryId, default: 0] += 1
        }
        // The budget keeps its own months whatever the month start, so its
        // pace does too. Overspent first, then everyday spending closest to its budget, then bills.
        let pace = data.budget
            .filter { $0.budgeted > 0 }
            .map { InsightsPaceLine(categoryId: $0.categoryId, name: $0.categoryName, spent: -$0.spent,
                                    budgeted: $0.budgeted, transactions: counts[$0.categoryId] ?? 0, available: $0.available) }
            .sorted { ($0.isOver ? 1 : 0, $0.isEveryday ? 1 : 0, $0.ratio) > ($1.isOver ? 1 : 0, $1.isEveryday ? 1 : 0, $1.ratio) }
        return InsightsOverview(
            cashFlow: flow,
            previousCashFlow: previousFlow,
            months: monthFlows(count: 6),
            dailyAverage: flow.spent / (range.lowerBound.days(until: range.upperBound) + 1),
            previousDailyAverage: previousFlow.spent / (previous.lowerBound.days(until: previous.upperBound) + 1),
            dayOfMonth: budgetPeriod.lowerBound.days(until: today) + 1,
            daysInMonth: budgetPeriod.lowerBound.days(until: budgetPeriod.upperBound) + 1,
            pace: pace,
            insights: insights(period, pace: pace)
        )
    }

    private func insights(_ period: InsightsPeriod, pace: [InsightsPaceLine]) -> [Insight] {
        var out: [Insight] = []
        let monthStart = data.budgetPeriod.lowerBound
        let day = monthStart.days(until: today) + 1
        let days = monthStart.days(until: data.budgetPeriod.upperBound) + 1
        for line in pace {
            if line.isOver {
                out.append(.overspent(categoryId: line.categoryId, name: line.name, over: -line.available))
            } else if line.isEveryday, line.spent > 0 {
                let projected = line.spent * days / day
                if projected > line.funds {
                    // The day the month's daily rate uses up the money.
                    let crossDay = (line.funds * day + line.spent - 1) / line.spent
                    let date = monthStart.adding(days: min(max(crossDay, day), days) - 1)
                    out.append(.onPaceToOverspend(categoryId: line.categoryId, name: line.name, date: date,
                                                  over: projected - line.funds))
                }
            }
        }
        let week = today...today.adding(days: 6)
        var dueCount = 0
        var dueOut = 0
        for schedule in schedules where schedule.amount < 0 && scope.contains(schedule.accountId) {
            if let other = schedule.transferAccountId, scope.contains(other) {
                continue
            }
            let hits = schedule.dates.count { week.contains($0) }
            dueCount += hits
            dueOut -= schedule.amount * hits
        }
        if dueCount > 0 {
            out.append(.schedulesDue(count: dueCount, out: dueOut))
        }
        if let up = spending(period, by: .category).changes.first(where: { $0.delta > 0 }) {
            out.append(.spendingUp(name: up.name, delta: up.delta))
        }
        return Array(out.prefix(Self.maxInsights))
    }

    /// The bucket a transaction falls in, with a display name. Names for the
    /// built-in buckets (uncategorized, no payee, untagged) are the view's to localize.
    private func key(of t: Transaction, by groupBy: InsightsGroupBy) -> (id: String, name: String) {
        switch groupBy {
        case .category:
            return (t.categoryId ?? Self.uncategorized, t.categoryId.flatMap { categories[$0]?.name } ?? t.categoryName ?? "")
        case .group:
            guard let category = t.categoryId.flatMap({ categories[$0] }) else { return (Self.uncategorized, "") }
            return (category.groupId, data.groupNames[category.groupId] ?? "")
        case .payee:
            let name = t.payeeName?.trimmingCharacters(in: .whitespaces) ?? ""
            return (t.payeeId ?? Self.noPayee, name)
        case .tag:
            let tags = TagFilter.extractHashtags(from: t.notes ?? "")
                .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
            if tags.isEmpty {
                return (Self.untagged, "")
            }
            let name = tags.joined(separator: " + ")
            return ("tag:" + name.lowercased(), name)
        case .account:
            return (t.accountId, accountNames[t.accountId] ?? t.accountId)
        }
    }

    private func spendingTotals(_ range: ClosedRange<DayDate>, by groupBy: InsightsGroupBy)
        -> [String: (name: String, amount: Int, ids: [String])] {
        var totals: [String: (name: String, amount: Int, ids: [String])] = [:]
        for row in rows(range) where row.kind == .expense {
            let (id, name) = key(of: row.transaction, by: groupBy)
            totals[id, default: (name, 0, [])].amount -= row.transaction.amount
            totals[id]?.ids.append(row.transaction.id)
        }
        return totals
    }

    func spending(_ period: InsightsPeriod, by groupBy: InsightsGroupBy) -> InsightsSpending {
        spending(period.range(today: today, rule: data.monthStartRule),
                 previous: period.previous(today: today, rule: data.monthStartRule), by: groupBy)
    }

    func spending(_ range: ClosedRange<DayDate>, previous: ClosedRange<DayDate>?, by groupBy: InsightsGroupBy) -> InsightsSpending {
        let current = spendingTotals(range, by: groupBy)
        let positive = current.filter { $0.value.amount > 0 }
        let total = positive.values.reduce(0) { $0 + $1.amount }
        let slices = positive.map { id, value in
            InsightsSlice(id: id, name: value.name, amount: value.amount,
                          share: total > 0 ? Double(value.amount) / Double(total) : 0, transactionIds: value.ids)
        }
        .sorted { ($0.amount, $1.name) > ($1.amount, $0.name) }
        var changes: [InsightsSliceChange] = []
        if let previous {
            let before = spendingTotals(previous, by: groupBy)
            changes = Set(current.keys).union(before.keys).map { id in
                InsightsSliceChange(id: id, name: current[id]?.name ?? before[id]?.name ?? "",
                                    current: max(current[id]?.amount ?? 0, 0),
                                    previous: max(before[id]?.amount ?? 0, 0))
            }
            .filter { $0.delta != 0 }
            .sorted { (abs($0.delta), $1.name) > (abs($1.delta), $0.name) }
        }
        return InsightsSpending(total: total, slices: slices, changes: changes)
    }

    /// Expense categories by spending over the last 12 months, largest first:
    /// the trend's choices.
    func trendCategories() -> [InsightsSlice] {
        spending(months.period(-11, from: today).lowerBound...today, previous: nil, by: .category).slices
    }

    /// Spending in one category (or all spending, for nil) per month over the
    /// last `count` months.
    func trend(categoryId: String?, count: Int = 12) -> InsightsTrend {
        let months = (0..<count).reversed().map { back in
            let period = self.months.period(-back, from: today)
            let ymd = period.lowerBound.yyyymmdd...period.upperBound.yyyymmdd
            let amount = classified.reduce(0) { sum, row in
                guard row.kind == .expense, ymd.contains(row.transaction.date),
                      categoryId == nil || (row.transaction.categoryId ?? Self.uncategorized) == categoryId else { return sum }
                return sum - row.transaction.amount
            }
            return InsightsMonthValue(month: self.months.name(-back, from: today), amount: amount)
        }
        return InsightsTrend(months: months)
    }

    /// Spending and income per day of the month holding `day`, up to today.
    func heatmap(month day: DayDate) -> [InsightsDay] {
        let period = months.period(0, from: day)
        let ymd = period.lowerBound.yyyymmdd...min(period.upperBound, today).yyyymmdd
        var byDay: [Int: [(transaction: Transaction, kind: Kind)]] = [:]
        for row in classified where ymd.contains(row.transaction.date) {
            byDay[row.transaction.date, default: []].append(row)
        }
        return (0...period.lowerBound.days(until: period.upperBound)).map { offset in
            let date = period.lowerBound.adding(days: offset)
            let rows = byDay[date.yyyymmdd] ?? []
            let spent = -rows.filter { $0.kind == .expense }.reduce(0) { $0 + $1.transaction.amount }
            let income = rows.filter { $0.kind == .income }.reduce(0) { $0 + $1.transaction.amount }
            return InsightsDay(date: date, amount: max(spent, 0), income: income, transactionIds: rows.map(\.transaction.id))
        }
    }

    func topPayees(_ period: InsightsPeriod, count: Int = 5) -> [InsightsSlice] {
        topPayees(period.range(today: today, rule: data.monthStartRule), count: count)
    }

    func topPayees(_ range: ClosedRange<DayDate>, count: Int = 5) -> [InsightsSlice] {
        Array(spending(range, previous: nil, by: .payee).slices.prefix(count))
    }

    /// Net worth across the chosen accounts, or every open one (and closed
    /// ones still holding a balance). Past month ends are walked back from today's balances by the
    /// transactions dated after them, so they agree with the balances shown.
    func netWorth(count: Int = 12) -> InsightsNetWorth {
        let accounts = data.accounts.filter { chosen?.contains($0.id) ?? (!$0.closed || $0.balance != 0) }
        let ids = Set(accounts.map(\.id))
        let total = accounts.reduce(0) { $0 + $1.balance }
        let history = data.transactions.filter { ids.contains($0.accountId) && !$0.tombstone && !$0.isParent }
        func value(at day: DayDate) -> Int {
            total - history.reduce(0) { $1.date > day.yyyymmdd ? $0 + $1.amount : $0 }
        }
        let months = (0..<count).reversed().map { back in
            InsightsMonthValue(month: self.months.name(-back, from: today),
                               amount: back == 0 ? total : value(at: self.months.period(-back, from: today).upperBound))
        }
        let balances = accounts
            .map { InsightsAccountBalance(id: $0.id, name: $0.name, balance: $0.balance, offBudget: $0.offBudget) }
            .sorted { $0.balance > $1.balance }
        return InsightsNetWorth(
            total: total,
            quarterChange: total - value(at: today.adding(months: -3)),
            months: months,
            assets: balances.filter { $0.balance > 0 }.reduce(0) { $0 + $1.balance },
            debts: balances.filter { $0.balance < 0 }.reduce(0) { $0 + $1.balance },
            accounts: balances
        )
    }

    /// The balance of the accounts in scope at the end of this month (as the
    /// month start setting draws it): today's balance plus every scheduled
    /// occurrence from today on. A transfer between two accounts in scope
    /// moves nothing.
    func forecast() -> InsightsForecast {
        let end = months.period(0, from: today).upperBound
        let start = data.accounts.filter { scope.contains($0.id) }.reduce(0) { $0 + $1.balance }
        var deltas: [DayDate: Int] = [:]
        for schedule in schedules {
            let out = scope.contains(schedule.accountId) ? schedule.amount : 0
            let into = schedule.transferAccountId.map(scope.contains) == true ? -schedule.amount : 0
            let amount = out + into
            for date in schedule.dates where date >= today && date <= end {
                deltas[date, default: 0] += amount
            }
        }
        var running = start
        var low = start
        for date in deltas.keys.sorted() {
            running += deltas[date] ?? 0
            low = min(low, running)
        }
        return InsightsForecast(date: end, start: start, end: running, low: low)
    }
}

extension DayDate {
    var monthStart: DayDate {
        DayDate(year: year, month: month, day: 1)
    }

    var monthEnd: DayDate {
        DayDate(year: year, month: month, day: DayDate.lastDay(year: year, month: month))
    }
}
