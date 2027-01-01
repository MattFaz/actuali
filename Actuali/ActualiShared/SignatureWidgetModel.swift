import Foundation

// The Signature widgets' data rules, kept free of WidgetKit and SwiftUI so the
// app's test target can reach them. The views live in ActualiWidgets.

/// The three tabs, in bar order. Raw values are persisted in the tab store.
enum SignatureTab: String, CaseIterable, Codable, Sendable {
    case overview, budget, bills
}

/// What the one Home Screen widget shows, chosen in its settings. Raw values
/// are persisted in every placement's saved settings, so they never change.
enum ActualiWidgetType: String, CaseIterable, Sendable {
    case signature, accountBalances, categoryBalances, netWorth, toBeBudgeted, upcomingBills, monthlySpending
    case recentTransactions, topSpending, dailyBurnRate, spendingVsLastMonth, largestTransactions, overspentAlerts

    /// The widget's kind, and the tab store's key for it. Permanent: it is
    /// Signature Dark's, so the placements saved under it carry over.
    static let kind = "SignatureDarkWidget"
}

/// The Signature design's colourways, the widget's Theme setting. Raw values
/// are persisted in saved settings, so they never change.
enum SignatureVariant: String, CaseIterable, Sendable {
    /// Dark in both appearances.
    case dark
    /// Light, or Dark's values in Dark Mode.
    case dynamic
    /// Its own light form, or an emerald after-dark one.
    case oldMoney
}

/// The selected tab, in the App Group defaults beside the snapshot. The tab
/// intent writes it; the timeline provider reads it. A selection lasts until
/// the next scheduled entry (midnight), so a scheduled refresh returns the
/// widget to Overview while an intent-triggered reload keeps the chosen tab.
struct SignatureTabStore {
    let defaults: UserDefaults

    /// nil without the app group, like WidgetSnapshotStore.standard().
    static func standard() -> SignatureTabStore? {
        WidgetSnapshotStore.appGroupID.flatMap(UserDefaults.init(suiteName:)).map(SignatureTabStore.init)
    }

    /// One selection per kind and family, so a Small and a Large of the same
    /// variant switch independently.
    private func key(kind: String, family: String) -> String {
        "signatureTab.\(kind).\(family)"
    }

    func select(_ tab: SignatureTab, kind: String, family: String, at date: Date) {
        defaults.set(["tab": tab.rawValue, "at": date.timeIntervalSince1970], forKey: key(kind: kind, family: family))
    }

    /// The stored tab when it was chosen since the start of `now`'s day,
    /// otherwise Overview.
    func tab(kind: String, family: String, at now: Date, calendar: Calendar = .current) -> SignatureTab {
        guard let stored = defaults.dictionary(forKey: key(kind: kind, family: family)),
              let raw = stored["tab"] as? String, let tab = SignatureTab(rawValue: raw),
              let at = stored["at"] as? TimeInterval,
              Date(timeIntervalSince1970: at) >= calendar.startOfDay(for: now)
        else { return .overview }
        return tab
    }
}

/// How a bill's dot reads (the standard's 6.2): due within 3 days or
/// overdue, due within the week, or later.
enum SignatureBillUrgency: Equatable {
    case soon, thisWeek, later
}

/// Every figure one Signature entry shows, from one snapshot version. All
/// amounts are integer cents; SignatureMoney rounds once, at display.
struct SignatureFigures: Equatable {
    let format: WidgetAmountFormat
    let balancesHidden: Bool
    /// YYYYMMDD for the entry's day.
    let today: Int
    /// A day in the calendar month the budget month is named after.
    let monthName: Date
    let dayOfMonth: Int
    let daysInMonth: Int

    let netWorth: Int
    let netWorthChange: Int?
    /// nil for tracking budgets.
    let toBudget: Int?
    /// This month's spending as a positive amount.
    let spending: Int
    let budgeted: Int

    /// The configured accounts, or the on-budget ones (Overview's default).
    let accounts: [WidgetAccountBalance]
    /// The configured categories, or the budget's first ones.
    let categories: [WidgetCategoryBalance]
    /// This month's outstanding bills (outflows due by month end, overdue
    /// ones included), soonest first.
    let bills: [WidgetBillItem]
    /// Set only when the next payday falls between today and month end and
    /// its account is in the snapshot (a snapshot can outlive its payday);
    /// otherwise the no-payday fallbacks (10.1) apply.
    let payday: WidgetPayday?
    let paydayAccount: WidgetAccountBalance?
    /// Every open account, to name a bill's source account.
    private let allAccounts: [WidgetAccountBalance]

    /// The most categories any size lists (the iPad Extra Large cap), so the
    /// Over Budget count is the same at every size.
    static let categoryLimit = 8
    /// The most accounts any size lists (the iPad Extra Large cap).
    static let accountLimit = 6

    /// nil when the snapshot fails the standard's 8.3 gate, which is the
    /// sync state: missing or undecodable (nil), written before the
    /// Signature fields existed, more than 72 hours old, or from before the
    /// start of `now`'s month.
    init?(
        snapshot: WidgetSnapshot?,
        accountIds: [String],
        categoryIds: [String],
        now: Date,
        calendar: Calendar = .current
    ) {
        guard let snapshot, let format = snapshot.amountFormat,
              now.timeIntervalSince(snapshot.generatedAt) <= Self.maxAge,
              let month = Self.month(of: snapshot, containing: now, calendar: calendar),
              snapshot.generatedAt >= month.start,
              snapshot.isForMonth(containing: now),
              let day = calendar.dateComponents([.day], from: month.start, to: now).day
        else { return nil }
        let monthEnd = Self.dateKey(of: month.last, calendar: calendar)

        self.format = format
        balancesHidden = snapshot.balancesHidden
        today = Self.dateKey(of: now, calendar: calendar)
        monthName = month.name
        dayOfMonth = day + 1
        daysInMonth = (calendar.dateComponents([.day], from: month.start, to: month.last).day ?? 0) + 1
        netWorth = snapshot.netWorth ?? 0
        netWorthChange = snapshot.netWorthChangeThisMonth
        toBudget = snapshot.toBudget
        spending = -(snapshot.totalSpent ?? 0)
        budgeted = snapshot.totalBudgeted ?? 0
        let allAccounts = snapshot.accounts ?? []
        self.allAccounts = allAccounts
        accounts = snapshot.accounts(matching: accountIds, limit: Self.accountLimit)
        categories = snapshot.categories(matching: categoryIds, limit: Self.categoryLimit)
        bills = ((snapshot.upcomingBills ?? []) + (snapshot.additionalBills ?? [])).filter {
            $0.amount < 0 && Self.dateKey(of: $0) <= monthEnd
        }
        let paydayAccount = snapshot.payday.flatMap { payday in allAccounts.first { $0.id == payday.accountId } }
        if let payday = snapshot.payday, payday.dateKey >= today, payday.dateKey <= monthEnd, let paydayAccount {
            self.payday = payday
            self.paydayAccount = paydayAccount
        } else {
            payday = nil
            self.paydayAccount = nil
        }
    }

    /// The month `now` is in: its first and last days, and a day in the
    /// calendar month it is named after. A month that follows the month start
    /// day brings its own dates.
    private static func month(
        of snapshot: WidgetSnapshot, containing now: Date, calendar: Calendar
    ) -> (start: Date, last: Date, name: Date)? {
        guard let dates = snapshot.monthDates else {
            guard let interval = calendar.dateInterval(of: .month, for: now),
                  let last = calendar.date(byAdding: .day, value: -1, to: interval.end) else { return nil }
            return (interval.start, last, interval.start)
        }
        let date = { (key: Int) in
            calendar.date(from: DateComponents(year: key / 10000, month: key / 100 % 100, day: key % 100))
        }
        let month = Int(snapshot.month.filter(\.isNumber)) ?? 0
        guard let start = date(dates.first), let last = date(dates.last), let name = date(month * 100 + 1) else { return nil }
        return (start, last, name)
    }

    private static func dateKey(of date: Date, calendar: Calendar) -> Int {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return (parts.year ?? 0) * 10000 + (parts.month ?? 0) * 100 + (parts.day ?? 0)
    }

    static let maxAge: TimeInterval = 72 * 3600

    static func dateKey(of bill: WidgetBillItem) -> Int {
        bill.dueYear * 10000 + bill.dueMonth * 100 + bill.dueDay
    }

    // MARK: - Bills

    /// What a bill costs, as a positive amount.
    static func cost(of bill: WidgetBillItem) -> Int {
        -bill.amount
    }

    /// Bills rows sum to this (4.3).
    var thisMonthTotal: Int {
        bills.reduce(0) { $0 + Self.cost(of: $1) }
    }

    /// Bills due before payday; every bill when no payday is known.
    var preBills: [WidgetBillItem] {
        guard let payday else { return bills }
        return bills.filter { Self.dateKey(of: $0) < payday.dateKey }
    }

    var afterBills: [WidgetBillItem] {
        guard let payday else { return [] }
        return bills.filter { Self.dateKey(of: $0) >= payday.dateKey }
    }

    /// The pre-payday rows' sum (4.3).
    var dueBeforePayday: Int {
        preBills.reduce(0) { $0 + Self.cost(of: $1) }
    }

    /// The payday account's balance minus Due Before Payday (4.3). nil
    /// without a payday, where Bills Due takes its tile (10.1).
    var safeToSpend: Int? {
        paydayAccount.map { $0.balance - dueBeforePayday }
    }

    var nextBill: WidgetBillItem? {
        bills.first
    }

    func account(of bill: WidgetBillItem) -> WidgetAccountBalance? {
        bill.accountId.flatMap { id in allAccounts.first { $0.id == id } }
    }

    /// Calendar days from today to the bill's due day; negative when overdue.
    func daysUntil(_ bill: WidgetBillItem, calendar: Calendar = .current) -> Int {
        let parts = { (key: Int) in DateComponents(year: key / 10000, month: key / 100 % 100, day: key % 100) }
        guard let from = calendar.date(from: parts(today)), let to = calendar.date(from: parts(Self.dateKey(of: bill))) else { return 0 }
        return calendar.dateComponents([.day], from: from, to: to).day ?? 0
    }

    func urgency(of bill: WidgetBillItem) -> SignatureBillUrgency {
        let days = daysUntil(bill)
        if bill.status == .overdue || days <= 3 {
            return .soon
        }
        return days <= 7 ? .thisWeek : .later
    }

    // MARK: - Budget

    /// Categories over budget, worst first. Empty when hidden: available
    /// keeps its raw cents under the mask, and the count would reveal which.
    var overBudget: [WidgetCategoryBalance] {
        balancesHidden ? [] : categories.filter(\.isOverspent).sorted { $0.available < $1.available }
    }

    /// Spending against the month's budget for the spending bar, capped at
    /// 1. 0 when hidden or with nothing budgeted.
    var spentFraction: Double {
        guard !balancesHidden, budgeted > 0 else { return 0 }
        return min(Double(max(spending, 0)) / Double(budgeted), 1)
    }

    /// Whole percent of the budget spent, rounded half-up; nil with nothing
    /// budgeted.
    var percentOfBudget: Int? {
        guard budgeted > 0 else { return nil }
        return (max(spending, 0) * 200 + budgeted) / (budgeted * 2)
    }

    /// A category row's bar: spending against budgeted, full when over. 0
    /// when hidden, so the fill can't leak the ratio.
    func barFraction(of category: WidgetCategoryBalance) -> Double {
        guard !balancesHidden else { return 0 }
        if category.isOverspent {
            return 1
        }
        guard let budgeted = category.budgeted, budgeted > 0 else { return 0 }
        return min(Double(max(-(category.spent ?? 0), 0)) / Double(budgeted), 1)
    }
}

/// Formats Signature amounts from cents with the budget's currency and number
/// format, masking every one when balances are hidden. Always the narrow
/// symbol ("$", not "USD" or "US$"), whatever Symbol Only says: the standard
/// fits every amount at a locked size, and the code form is the widest.
struct SignatureMoney {
    let format: WidgetAmountFormat
    let hidden: Bool
    let locale: Locale

    /// BudgetStore.hiddenBalanceText, the mask every shipped widget shows.
    static let mask = "\u{2022}\u{2022}\u{2022}\u{2022}"

    /// Rounds half-up (away from zero) to whole currency units, still in
    /// cents. Display only; nothing feeds this back into a calculation.
    static func roundedToWholeUnits(_ cents: Int) -> Int {
        let units = (abs(cents) + 50) / 100
        return (cents < 0 ? -units : units) * 100
    }

    /// Heroes, rows and panels: with cents, unless the budget hides them.
    func amount(_ cents: Int) -> String {
        format.hideDecimalPlaces ? wholeUnits(cents) : string(cents, wholeUnits: false)
    }

    /// Small tiles and the Small Net Worth hero (the standard's 4.4).
    func wholeUnits(_ cents: Int) -> String {
        string(Self.roundedToWholeUnits(cents), wholeUnits: true)
    }

    /// Whole units without the currency symbol, the last step before an
    /// amount would truncate: a symbol after the number ("49,032 $") runs
    /// wider than Small's hero in most locales. The symbol gives way; the
    /// figure stays whole.
    func bareWholeUnits(_ cents: Int) -> String {
        guard !hidden else { return Self.mask }
        return CurrencyAmountFormat.string(
            cents: Self.roundedToWholeUnits(cents), currencyCode: "", narrowSymbol: false, wholeUnits: true,
            numberFormat: ActualNumberFormat(rawValue: format.numberFormat) ?? .commaDot, locale: locale
        )
    }

    /// A leading "+" on gains, as the Net Worth change line shows.
    func signed(_ cents: Int) -> String {
        guard !hidden else { return Self.mask }
        return cents > 0 ? "+" + amount(cents) : amount(cents)
    }

    private func string(_ cents: Int, wholeUnits: Bool) -> String {
        guard !hidden else { return Self.mask }
        let value = CurrencyAmountFormat.string(
            cents: cents, currencyCode: format.currencyCode, narrowSymbol: true,
            wholeUnits: wholeUnits, numberFormat: ActualNumberFormat(rawValue: format.numberFormat) ?? .commaDot,
            locale: locale
        )
        // Foundation falls back to the ISO code for some narrow symbols.
        let code = format.currencyCode
        guard code.count == 3, code.allSatisfy(\.isLetter), value.contains(code) else { return value }
        let symbol = currencyOptions.first { $0.code == code && $0.symbol != code }?.symbol
        return value.replacingOccurrences(of: code, with: symbol ?? "")
            .trimmingCharacters(in: .whitespaces)
    }
}

/// When the provider's entries fall and which tab each shows (7.3): the
/// first entry shows the stored tab; later ones, scheduled, show Overview.
enum SignatureTimeline {
    /// Now, the moment the snapshot turns stale if that comes first, and the
    /// next midnight (the refresh date), so a day change, a month rollover or
    /// a stale snapshot each redraws without the app.
    static func dates(now: Date, generatedAt: Date?, calendar: Calendar = .current) -> [Date] {
        let midnight = nextMidnight(after: now, calendar: calendar)
        // Exactly 72 hours is still fresh. Schedule the first stale second.
        let stale = generatedAt.map { $0.addingTimeInterval(SignatureFigures.maxAge + 1) }
        return [now] + [stale].compactMap(\.self).filter { $0 > now && $0 < midnight } + [midnight]
    }

    static func nextMidnight(after now: Date, calendar: Calendar = .current) -> Date {
        calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)) ?? now.addingTimeInterval(86400)
    }

    static func tab(forEntryAt index: Int, stored: SignatureTab) -> SignatureTab {
        index == 0 ? stored : .overview
    }
}

/// Empties `dropOrder`'s indices one row at a time, the first listed until
/// it's empty, then the next. The first step is `start` itself.
enum SignatureLadder {
    static func steps(from start: [Int], dropOrder: [Int]) -> [[Int]] {
        var caps = start
        var steps = [caps]
        while let index = dropOrder.first(where: { caps[$0] > 0 }) {
            caps[index] -= 1
            steps.append(caps)
        }
        return steps
    }
}

extension WidgetCategoryBalance {
    /// The name's leading emoji as a row marker, and the name without it.
    var signatureMarkerAndName: (marker: String?, name: String) {
        guard let first = name.first, let scalar = first.unicodeScalars.first, scalar.properties.isEmoji,
              scalar.properties.isEmojiPresentation || first.unicodeScalars.count > 1
        else { return (nil, name) }
        return (String(first), name.dropFirst().trimmingCharacters(in: .whitespaces))
    }
}
