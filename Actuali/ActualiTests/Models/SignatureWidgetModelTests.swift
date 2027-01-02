import Foundation
import Testing
import UIKit
@testable import Actuali

/// The Signature widgets' data rules: the freshness gate (standard 8.3), tab
/// state (7.2, 7.3), configuration filtering (4.7, 10.4), the reconciliation
/// equalities (4.3), the no-payday fallbacks (10.1) and display rounding (4.5).
struct SignatureWidgetModelTests {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        return calendar
    }

    private func date(_ year: Int, _ month: Int, _ day: Int, hour: Int = 10) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour)) ?? .distantPast
    }

    private func bill(
        _ id: String, _ amount: Int, day: Int, month: Int = 12, year: Int = 2026, status: WidgetBillItem.Status = .upcoming
    ) -> WidgetBillItem {
        WidgetBillItem(id: id, title: id, amount: amount, formattedAmount: "", dueDay: day, dueMonth: month,
                       dueYear: year, status: status, accountId: "everyday")
    }

    private func account(_ id: String, balance: Int, offBudget: Bool = false) -> WidgetAccountBalance {
        WidgetAccountBalance(id: id, name: id, balance: balance, formattedBalance: "", type: "checking", offBudget: offBudget)
    }

    /// The approved mockups' December: six bills, payday on the 19th.
    private func snapshot(generatedAt: Date? = nil, month: String = "2026-12") -> WidgetSnapshot {
        var snapshot = WidgetSnapshot(
            month: month, generatedAt: generatedAt ?? date(2026, 12, 7), balancesHidden: false,
            categories: [
                WidgetCategoryBalance(id: "groceries", name: "🛒 Groceries", available: 18800, formattedAvailable: "", budgeted: 50000, spent: -31200),
                WidgetCategoryBalance(id: "transport", name: "Transport", available: -2200, formattedAvailable: "", budgeted: 10000, spent: -12200),
                WidgetCategoryBalance(id: "gifts", name: "Gifts", available: 7100, formattedAvailable: "", budgeted: 15000, spent: -7900),
            ]
        )
        snapshot.accounts = [
            account("everyday", balance: 177_020),
            account("savings", balance: 3_845_000),
            account("brokerage", balance: 900_000, offBudget: true),
        ]
        snapshot.netWorth = 4_922_020
        snapshot.upcomingBills = [
            bill("loan", -31200, day: 10), bill("energy", -11800, day: 15), bill("health", -5600, day: 17),
            bill("salary", 420_000, day: 19), bill("rates", -21400, day: 22), bill("internet", -7900, day: 28),
            bill("water", -6400, day: 29), bill("january", -9900, day: 3, month: 1, year: 2027),
        ]
        snapshot.payday = WidgetPayday(day: 19, month: 12, year: 2026, accountId: "everyday")
        snapshot.amountFormat = WidgetAmountFormat(currencyCode: "USD", numberFormat: "comma-dot", hideDecimalPlaces: false)
        return snapshot
    }

    private func figures(
        _ snapshot: WidgetSnapshot?, now: Date? = nil, accounts: [String] = [], categories: [String] = []
    ) -> SignatureFigures? {
        SignatureFigures(snapshot: snapshot, accountIds: accounts, categoryIds: categories, now: now ?? date(2026, 12, 7), calendar: calendar)
    }

    // MARK: - Freshness gate (8.3)

    @Test func missingSnapshotShowsTheSyncState() {
        #expect(figures(nil) == nil)
    }

    @Test func corruptedSnapshotShowsTheSyncState() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("SignatureTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let store = WidgetSnapshotStore(containerURL: dir)
        try Data("{\"month\": \"2026-12\", \"generatedAt\": ".utf8).write(to: store.fileURL)

        #expect(figures(store.read()) == nil)
    }

    @Test func snapshotOlderThan72HoursShowsTheSyncState() {
        let generated = date(2026, 12, 2)
        #expect(figures(snapshot(generatedAt: generated), now: generated.addingTimeInterval(72 * 3600)) != nil)
        #expect(figures(snapshot(generatedAt: generated), now: generated.addingTimeInterval(72 * 3600 + 1)) == nil)
    }

    @Test func snapshotFromThePreviousMonthShowsTheSyncState() {
        // Eleven hours old, so only the month boundary rejects it.
        let lastMonth = snapshot(generatedAt: date(2026, 11, 30, hour: 23), month: "2026-11")
        #expect(figures(lastMonth, now: date(2026, 12, 1, hour: 10)) == nil)
    }

    @Test func snapshotWrittenBeforeTheSignatureFieldsShowsTheSyncState() {
        var unformatted = snapshot()
        unformatted.amountFormat = nil
        #expect(figures(unformatted) == nil)
    }

    /// Earlier builds wrote snapshotID; a snapshot still carrying it must
    /// decode and render.
    @Test func snapshotWithRetiredFieldsStillDecodes() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("SignatureTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let store = WidgetSnapshotStore(containerURL: dir)
        try store.write(snapshot())
        var object = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: store.fileURL)) as? [String: Any])
        object["snapshotID"] = "v1"
        try JSONSerialization.data(withJSONObject: object).write(to: store.fileURL)

        let decoded = try #require(store.read())
        #expect(decoded == snapshot())
        #expect(figures(decoded) != nil)
    }

    @Test func freshSnapshotRendersItsFigures() throws {
        let fresh = try #require(figures(snapshot()))
        #expect(fresh.netWorth == 4_922_020)
        #expect(fresh.dayOfMonth == 7)
        #expect(fresh.daysInMonth == 31)
    }

    /// With day 25, Dec 7 is in November's Nov 25 - Dec 24, so bills after Dec 24 belong to the next month.
    @Test func aMonthWithItsOwnDatesCountsInThem() throws {
        var paydayMonth = snapshot(month: "2026-11")
        paydayMonth.monthDates = WidgetMonthDates(first: 20_261_125, last: 20_261_224)
        let shown = try #require(figures(paydayMonth))
        #expect(shown.dayOfMonth == 13)
        #expect(shown.daysInMonth == 30)
        #expect(calendar.component(.month, from: shown.monthName) == 11)
        #expect(shown.bills.map(\.id) == ["loan", "energy", "health", "rates"])
        #expect(figures(paydayMonth, now: date(2026, 12, 25, hour: 1)) == nil)
    }

    // MARK: - The Home Screen widget

    /// Saved placements are keyed to the kind and their settings hold these
    /// raw values, so changing any of them resets or drops placements.
    @Test func kindAndPersistedRawValuesNeverChange() {
        #expect(ActualiWidgetType.kind == "SignatureDarkWidget")
        #expect(ActualiWidgetType.allCases.map(\.rawValue) == [
            "signature", "accountBalances", "categoryBalances", "netWorth", "toBeBudgeted", "upcomingBills",
            "monthlySpending", "recentTransactions", "topSpending", "dailyBurnRate", "spendingVsLastMonth",
            "largestTransactions", "overspentAlerts",
        ])
        #expect(SignatureVariant.allCases.map(\.rawValue) == ["dark", "dynamic", "oldMoney"])
    }

    // MARK: - Tabs (7.2, 7.3)

    private func tabStore() throws -> SignatureTabStore {
        let defaults = try #require(UserDefaults(suiteName: "SignatureTabTests-\(UUID().uuidString)"))
        return SignatureTabStore(defaults: defaults)
    }

    @Test func selectedTabIsReadBackFromTheSharedStore() throws {
        let store = try tabStore()
        let now = date(2026, 12, 7)
        #expect(store.tab(kind: ActualiWidgetType.kind, family: "systemLarge", at: now, calendar: calendar) == .overview)

        store.select(.bills, kind: ActualiWidgetType.kind, family: "systemLarge", at: now)

        #expect(store.tab(kind: ActualiWidgetType.kind, family: "systemLarge", at: now.addingTimeInterval(60), calendar: calendar) == .bills)
        // Another size, or another kind, keeps its own tab.
        #expect(store.tab(kind: ActualiWidgetType.kind, family: "systemSmall", at: now, calendar: calendar) == .overview)
        #expect(store.tab(kind: "OtherWidget", family: "systemLarge", at: now, calendar: calendar) == .overview)
    }

    @Test func selectionLapsesAtTheNextScheduledRefresh() throws {
        let store = try tabStore()
        store.select(.budget, kind: "k", family: "f", at: date(2026, 12, 7, hour: 23))

        #expect(store.tab(kind: "k", family: "f", at: date(2026, 12, 8, hour: 0), calendar: calendar) == .overview)
    }

    @Test func onlyTheFirstEntryShowsTheStoredTab() {
        #expect(SignatureTimeline.tab(forEntryAt: 0, stored: .bills) == .bills)
        #expect(SignatureTimeline.tab(forEntryAt: 1, stored: .bills) == .overview)
        #expect(SignatureTimeline.tab(forEntryAt: 2, stored: .budget) == .overview)
    }

    @Test func timelineSchedulesMidnightAndTheStaleMoment() {
        let now = date(2026, 12, 7, hour: 10)
        let midnight = date(2026, 12, 8, hour: 0)
        #expect(SignatureTimeline.dates(now: now, generatedAt: now, calendar: calendar) == [now, midnight])
        // A snapshot turning stale before midnight gets its own entry.
        let generated = now.addingTimeInterval(-71 * 3600)
        let stale = generated.addingTimeInterval(72 * 3600 + 1)
        let dates = SignatureTimeline.dates(now: now, generatedAt: generated, calendar: calendar)
        #expect(dates == [now, stale, midnight])
        #expect(figures(snapshot(generatedAt: generated), now: dates[1]) == nil)
    }

    // MARK: - Configuration (4.7, 10.4)

    @Test func selectedAccountsShowInTheirOrderAndDeletedOnesAreSkipped() throws {
        let chosen = try #require(figures(snapshot(), accounts: ["brokerage", "deleted", "everyday"]))
        #expect(chosen.accounts.map(\.id) == ["brokerage", "everyday"])
    }

    @Test func noAccountsSelectedFallsBackToOnBudgetAccounts() throws {
        let unconfigured = try #require(figures(snapshot()))
        #expect(unconfigured.accounts.map(\.id) == ["everyday", "savings"])
    }

    @Test func selectedCategoriesFilterAndNoneFallsBackToTheFirstOnes() throws {
        let chosen = try #require(figures(snapshot(), categories: ["gifts", "gone"]))
        #expect(chosen.categories.map(\.id) == ["gifts"])
        #expect(chosen.overBudget.isEmpty)
        let unconfigured = try #require(figures(snapshot()))
        #expect(unconfigured.categories.map(\.id) == ["groceries", "transport", "gifts"])
        #expect(unconfigured.overBudget.map(\.id) == ["transport"])
    }

    // MARK: - Reconciliation (4.3)

    @Test func billRowsReconcileWithEveryTotal() throws {
        let december = try #require(figures(snapshot()))

        // Income and next month's bill stay out.
        #expect(december.bills.map(\.id) == ["loan", "energy", "health", "rates", "internet", "water"])
        #expect(december.thisMonthTotal == december.bills.map(SignatureFigures.cost).reduce(0, +))
        #expect(december.thisMonthTotal == 84300)
        #expect(december.preBills.map(\.id) == ["loan", "energy", "health"])
        #expect(december.afterBills.map(\.id) == ["rates", "internet", "water"])
        #expect(december.dueBeforePayday == december.preBills.map(SignatureFigures.cost).reduce(0, +))
        #expect(december.dueBeforePayday == 48600)
        #expect(december.safeToSpend == 177_020 - december.dueBeforePayday)
        #expect(december.safeToSpend == 128_420)
    }

    @Test func nextBillAndItsSourceAccount() throws {
        let december = try #require(figures(snapshot()))
        let next = try #require(december.nextBill)
        #expect(next.id == "loan")
        #expect(december.account(of: next)?.id == "everyday")
        #expect(december.daysUntil(next, calendar: calendar) == 3)
        #expect(december.urgency(of: next) == .soon)
        #expect(december.urgency(of: bill("week", -100, day: 14)) == .thisWeek)
        #expect(december.urgency(of: bill("later", -100, day: 15)) == .later)
        #expect(december.urgency(of: bill("late", -100, day: 20, status: .overdue)) == .soon)
    }

    // MARK: - No payday (10.1)

    @Test func withoutAPaydayBillsDueReplacesSafeToSpend() throws {
        var noPayday = snapshot()
        noPayday.payday = nil
        let figures = try #require(figures(noPayday))

        #expect(figures.payday == nil)
        #expect(figures.safeToSpend == nil)
        #expect(figures.afterBills.isEmpty)
        #expect(figures.preBills == figures.bills)
        #expect(figures.thisMonthTotal == 84300)
    }

    @Test func aPaydayNextMonthOrOnAMissingAccountCountsAsNone() {
        var nextMonth = snapshot()
        nextMonth.payday = WidgetPayday(day: 2, month: 1, year: 2027, accountId: "everyday")
        #expect(figures(nextMonth)?.safeToSpend == nil)

        var closedAccount = snapshot()
        closedAccount.payday = WidgetPayday(day: 19, month: 12, year: 2026, accountId: "closed")
        #expect(figures(closedAccount)?.payday == nil)
    }

    /// A snapshot can be up to 72 hours old, so its payday may have passed;
    /// it then drives neither Safe to Spend nor the Before/After grouping.
    @Test func aPaydayThatHasPassedCountsAsNone() throws {
        let stale = snapshot(generatedAt: date(2026, 12, 18))
        let afterPayday = try #require(figures(stale, now: date(2026, 12, 20)))
        #expect(afterPayday.payday == nil)
        #expect(afterPayday.safeToSpend == nil)
        #expect(afterPayday.afterBills.isEmpty)
        #expect(try #require(figures(stale, now: date(2026, 12, 19))).payday != nil)
    }

    // MARK: - Hidden balances (4.6)

    @Test func hiddenBalancesMaskEveryAmountIncludingDerivedOnes() {
        let money = SignatureMoney(
            format: WidgetAmountFormat(currencyCode: "USD", numberFormat: "comma-dot", hideDecimalPlaces: false),
            hidden: true, locale: Locale(identifier: "en_US")
        )
        #expect(money.amount(128_420) == SignatureMoney.mask)
        #expect(money.wholeUnits(48600) == SignatureMoney.mask)
        #expect(money.signed(61240) == SignatureMoney.mask)
        #expect(money.bareWholeUnits(4_903_150) == SignatureMoney.mask)
    }

    // MARK: - Rounding (4.5)

    @Test func roundedToZeroCarryoverDoesNotShowAnOverspentSignatureBar() throws {
        let categoryBudget = CategoryBudget(
            month: "2026-12",
            categoryId: "carryover",
            categoryName: "Carryover",
            groupId: "g1",
            groupName: "Everyday",
            groupSortOrder: 0,
            categorySortOrder: 0,
            budgeted: 10000,
            spent: -4000,
            available: -47,
            carryover: -6047
        )
        let snapshot = WidgetSnapshot.make(
            from: [categoryBudget],
            month: "2026-12",
            balancesHidden: false,
            generatedAt: date(2026, 12, 7),
            format: { "$\($0)" },
            amountFormat: WidgetAmountFormat(
                currencyCode: "USD",
                numberFormat: "comma-dot",
                hideDecimalPlaces: true
            )
        )
        let category = try #require(snapshot.categories.first)
        let values = try #require(figures(snapshot))

        #expect(category.available == -47)
        #expect(category.amountTone == .muted)
        #expect(!category.showsOverspentWarning(balancesHidden: false))
        #expect(values.overBudget.isEmpty)
        #expect(values.barFraction(of: category) == 0.4)
    }

    @Test func wholeUnitsRoundHalfUpOnceAtDisplay() {
        #expect(CurrencyAmountFormat.roundedToWholeUnits(128_450) == 128_500)
        #expect(CurrencyAmountFormat.roundedToWholeUnits(128_449) == 128_400)
        #expect(CurrencyAmountFormat.roundedToWholeUnits(-150) == -200)
        #expect(CurrencyAmountFormat.roundedToWholeUnits(-149) == -100)
        let money = SignatureMoney(
            format: WidgetAmountFormat(currencyCode: "USD", numberFormat: "comma-dot", hideDecimalPlaces: false),
            hidden: false, locale: Locale(identifier: "en_US")
        )
        #expect(money.wholeUnits(128_450) == "$1,285")
        #expect(money.amount(128_450) == "$1,284.50")
        #expect(money.signed(61240) == "+$612.40")
    }

    // MARK: - Currency symbol

    private func money(_ code: String, numberFormat: String = "comma-dot", locale: String) -> SignatureMoney {
        SignatureMoney(
            format: WidgetAmountFormat(currencyCode: code, numberFormat: numberFormat, hideDecimalPlaces: false),
            hidden: false, locale: Locale(identifier: locale)
        )
    }

    /// Every form takes the currency's symbol whatever Symbol Only says; with
    /// it off, en_AU would spell US dollars "USD".
    @Test(arguments: [
        ("USD", "en_AU", "$49,032", "$49,031.50", "+$612.40"),
        ("AUD", "en_AU", "$49,032", "$49,031.50", "+$612.40"),
        ("GBP", "en_GB", "£49,032", "£49,031.50", "+£612.40"),
        ("EUR", "de_DE", "49,032\u{A0}€", "49,031.50\u{A0}€", "+612.40\u{A0}€"),
    ])
    func amountsShowTheCurrencySymbol(code: String, locale: String, whole: String, full: String, signed: String) {
        let money = money(code, locale: locale)
        #expect(money.wholeUnits(4_903_150) == whole)
        #expect(money.amount(4_903_150) == full)
        #expect(money.signed(61240) == signed)
    }

    @Test(arguments: [("CHF", "Fr"), ("AED", "د.إ")])
    func currencyCodeFallbackUsesTheSettingsSymbol(code: String, symbol: String) {
        let value = money(code, locale: "en_US").amount(1230)
        #expect(value.contains(symbol))
        #expect(!value.contains(code))
    }

    @Test func codeDisplayPreferenceStillShowsTheSymbol() {
        let money = money("USD", locale: "en_AU")
        for text in [money.wholeUnits(2300), money.amount(1_050_000), money.signed(277_148), money.wholeUnits(-164_285)] {
            #expect(text.contains("$"))
            #expect(!text.contains("USD") && !text.contains("US$"))
        }
    }

    /// Currency "None" is the app's only way to hide the symbol, and it
    /// leaves no currency to take one from, so amounts stay plain numbers.
    @Test func noCurrencyHasNoSymbolToShow() {
        let money = money("", locale: "en_US")
        #expect(money.wholeUnits(4_903_150) == "49,032")
        #expect(money.amount(4_903_150) == "49,031.50")
    }

    /// The last fallback before an amount would truncate: the same rounded
    /// figure in the budget's number format, without the symbol.
    @Test func bareWholeUnitsDropOnlyTheSymbol() {
        let money = money("EUR", numberFormat: "dot-comma", locale: "fr_FR")
        #expect(money.wholeUnits(4_903_150) == "49.032\u{A0}€")
        #expect(money.bareWholeUnits(4_903_150) == "49.032")
        #expect(money.bareWholeUnits(-164_285) == "-1.643")
    }

    /// The hero's ladder at Small's 134pt and the locked 32pt heavy: cents
    /// go, then the symbol form condenses, and only a figure too wide even
    /// condensed drops its suffix symbol (D11), condensed and untruncated.
    @Test func smallHeroCondensesBeforeTheSymbolDrops() {
        let width = { (text: String, condensed: Bool) in
            let font = UIFont.systemFont(ofSize: 32, weight: .heavy, width: condensed ? .condensed : .standard)
            return (text as NSString).size(withAttributes: [.font: font]).width
        }
        let french = money("EUR", numberFormat: "space-comma", locale: "fr_FR")
        #expect(width(french.wholeUnits(4_903_150), false) > 134)
        #expect(width(french.wholeUnits(4_903_150), true) <= 134)
        #expect(width(french.wholeUnits(999_999_900), true) > 134)
        #expect(width(french.bareWholeUnits(999_999_900), true) <= 134)
    }

    @Test func percentOfBudgetRoundsHalfUp() throws {
        var spent = snapshot()
        spent.totalBudgeted = 320_000
        spent.totalSpent = -184_200
        #expect(try #require(figures(spent)).percentOfBudget == 58)
        spent.totalBudgeted = 200
        spent.totalSpent = -1
        #expect(try #require(figures(spent)).percentOfBudget == 1)
    }

    // MARK: - Row ladder (11.2)

    @Test func ladderDropsAfterPaydayRowsBeforePrePaydayRows() {
        #expect(SignatureLadder.steps(from: [2, 2], dropOrder: [1, 0]) == [[2, 2], [2, 1], [2, 0], [1, 0], [0, 0]])
        #expect(SignatureLadder.steps(from: [3], dropOrder: [0]) == [[3], [2], [1], [0]])
    }

    // MARK: - Snapshot payload (8.2, 8.6)

    private func schedule(
        _ id: String, amount: Int, day: Int, accountId: String = "a1", payeeId: String? = nil, completed: Bool = false
    ) -> ScheduleSummary {
        ScheduleSummary(
            id: id, name: id, ruleId: nil,
            nextDate: DayDate(year: 2026, month: 12, day: day), nextDateRowId: nil, baseNextDateTs: nil,
            accountId: accountId, payeeId: payeeId,
            amount: .fixed(amount), amountOp: .isExactly, dateOp: nil,
            dateCondition: nil, postsTransaction: true, completed: completed,
            customUpcomingLength: nil, sortOrder: nil, isCustom: false,
            conditionsJSON: nil, actionsJSON: nil
        )
    }

    private func transaction(_ id: String, date: Int, amount: Int, accountId: String = "a1") -> Transaction {
        Transaction(
            id: id, accountId: accountId, date: date, amount: amount,
            payeeId: nil, payeeName: nil, categoryId: nil, categoryName: nil,
            notes: nil, cleared: false, reconciled: false, transferId: nil,
            isParent: false, parentId: nil, tombstone: false, sortOrder: nil, importedPayee: nil
        )
    }

    private let checking = Account(id: "a1", name: "Checking", type: .checking, offBudget: false, closed: false, sortOrder: 1, balance: 0)
    private let closed = Account(id: "old", name: "Old", type: .checking, offBudget: false, closed: true, sortOrder: 2, balance: 0)
    private let card = Account(id: "card", name: "Card", type: .credit, offBudget: false, closed: false, sortOrder: 3, balance: 0)
    /// Checking's transfer payee, as a card payment scheduled from the card sees it.
    private let checkingTransfer = Payee(id: "transfer-a1", name: "Checking", transferAccountId: "a1")
    private let holding = Account(id: "holding", name: "Holding", type: .savings, offBudget: true, closed: false, sortOrder: 4, balance: 0)
    private let loan = Account(id: "loan", name: "Loan", type: .debt, offBudget: true, closed: false, sortOrder: 5, balance: 0)
    private let holdingTransfer = Payee(id: "transfer-holding", name: "Holding", transferAccountId: "holding")
    private let employer = Payee(id: "employer", name: "Employer", transferAccountId: nil)

    private func made(
        schedules: [ScheduleSummary] = [], transactions: [Transaction] = [], statuses: [String: ScheduleStatus] = [:]
    ) -> WidgetSnapshot {
        WidgetSnapshot.make(
            from: [], month: "2026-12", balancesHidden: false, generatedAt: date(2026, 12, 7),
            format: { "$\($0)" }, accounts: [checking, closed, card, holding, loan], schedules: schedules, scheduleStatuses: statuses,
            payees: [checkingTransfer, holdingTransfer, employer], transactions: transactions,
            amountFormat: WidgetAmountFormat(currencyCode: "USD", numberFormat: "comma-dot", hideDecimalPlaces: false)
        )
    }

    @Test func billsBeyondTheRowLimitStillReduceSafeToSpend() throws {
        let bills = (0..<WidgetRowLimits.fitted).map { schedule("bill-\($0)", amount: -100, day: 8) }
        let snapshot = made(schedules: bills + [
            schedule("rent", amount: -100_000, day: 9),
            schedule("pay", amount: 200_000, day: 10),
            schedule("phone", amount: -3000, day: 11),
        ])
        let values = try #require(figures(snapshot))
        #expect(snapshot.upcomingBills?.count == WidgetRowLimits.fitted)
        #expect(values.safeToSpend == -(100_000 + WidgetRowLimits.fitted * 100))
        #expect(values.thisMonthTotal == 103_000 + WidgetRowLimits.fitted * 100)
    }

    @Test func snapshotCarriesItsFormatAndBillAccounts() {
        let snapshot = made(schedules: [schedule("rent", amount: -1000, day: 10)])
        #expect(snapshot.amountFormat?.currencyCode == "USD")
        #expect(snapshot.upcomingBills?.first?.accountId == "a1")
    }

    @Test func paydayIsTheNextIncomeScheduleStillToCome() {
        let snapshot = made(schedules: [
            schedule("rent", amount: -1000, day: 8),
            schedule("missed-pay", amount: 5000, day: 5),
            schedule("closed-pay", amount: 5000, day: 9, accountId: "old"),
            schedule("done-pay", amount: 5000, day: 10, completed: true),
            schedule("pay", amount: 5000, day: 19),
            schedule("bonus", amount: 5000, day: 24),
        ])
        #expect(snapshot.payday == WidgetPayday(day: 19, month: 12, year: 2026, accountId: "a1"))
    }

    @Test func aTransferIntoAnAccountIsNotAPayday() {
        let snapshot = made(schedules: [
            schedule("card-payment", amount: 12853, day: 8, accountId: "card", payeeId: "transfer-a1"),
            schedule("pay", amount: 5000, day: 19, payeeId: "employer"),
        ])
        #expect(snapshot.payday == WidgetPayday(day: 19, month: 12, year: 2026, accountId: "a1"))
    }

    @Test func onlyATransferIntoAnAccountMeansNoPayday() {
        let snapshot = made(schedules: [
            schedule("card-payment", amount: 12853, day: 8, accountId: "card", payeeId: "transfer-a1"),
        ])
        #expect(snapshot.payday == nil)
    }

    @Test func aTransferFromAnOffBudgetAccountIntoTheBudgetIsAPayday() {
        let snapshot = made(schedules: [schedule("pay", amount: 5000, day: 8, payeeId: "transfer-holding")])
        #expect(snapshot.payday == WidgetPayday(day: 8, month: 12, year: 2026, accountId: "a1"))
    }

    @Test(arguments: ["transfer-a1", "transfer-holding"])
    func aTransferIntoAnOffBudgetAccountIsNotAPayday(payeeId: String) {
        let snapshot = made(schedules: [
            schedule("loan-payment", amount: 5000, day: 8, accountId: "loan", payeeId: payeeId),
        ])
        #expect(snapshot.payday == nil)
    }

    @Test func anIncomeScheduleWithANonTransferPayeeIsStillThePayday() {
        let snapshot = made(schedules: [schedule("pay", amount: 5000, day: 8, payeeId: "employer")])
        #expect(snapshot.payday == WidgetPayday(day: 8, month: 12, year: 2026, accountId: "a1"))
    }

    @Test func noIncomeScheduleMeansNoPayday() {
        #expect(made(schedules: [schedule("rent", amount: -1000, day: 8)]).payday == nil)
    }

    @Test func netWorthChangeSumsOpenAccountsSinceTheFirst() {
        let snapshot = made(transactions: [
            transaction("pay", date: 20_261_205, amount: 50000),
            transaction("rent", date: 20_261_202, amount: -20000),
            transaction("post-dated", date: 20_261_228, amount: -1000),
            transaction("closed", date: 20_261_203, amount: -7777, accountId: "old"),
            transaction("november", date: 20_261_130, amount: -9999),
        ])
        #expect(snapshot.netWorthChangeThisMonth == 29000)
    }

    @Test func netWorthChangeIsUnknownWhenTheLoadedPageStopsShortOfTheFirst() {
        let page = (0..<BudgetDatabase.transactionPageSize).map { transaction("t\($0)", date: 20_261_205, amount: -1) }
        #expect(made(transactions: page).netWorthChangeThisMonth == nil)
    }
}
