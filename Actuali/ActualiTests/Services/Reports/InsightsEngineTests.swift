import Foundation
import Testing
@testable import Actuali

/// Mirrors Actua's InsightsEngineTest, so both apps give the same answers.
struct InsightsEngineTests {
    private let today = DayDate(year: 2026, month: 12, day: 15)

    private let accounts = [
        Account(id: "chq", name: "Chequing", type: .checking, offBudget: false, closed: false, sortOrder: 0, balance: 412_000),
        Account(id: "card", name: "Credit card", type: .credit, offBudget: false, closed: false, sortOrder: 1, balance: -129_000),
        Account(id: "inv", name: "Investments", type: .investment, offBudget: true, closed: false, sortOrder: 2, balance: 2_240_000),
    ]

    private let categories = [
        Category(id: "food", name: "Groceries", groupId: "g1", isIncome: false, hidden: false, sortOrder: 0),
        Category(id: "dine", name: "Dining", groupId: "g1", isIncome: false, hidden: false, sortOrder: 1),
        Category(id: "rent", name: "Housing", groupId: "g2", isIncome: false, hidden: false, sortOrder: 2),
        Category(id: "pay", name: "Salary", groupId: "inc", isIncome: true, hidden: false, sortOrder: 3),
    ]

    private func tx(
        _ date: Int, _ amount: Int, _ category: String? = nil, account: String = "chq", payee: String? = nil,
        transferTo: String? = nil, notes: String? = nil, schedule: String? = nil, startingBalance: Bool = false
    ) -> Transaction {
        Transaction(id: UUID().uuidString, accountId: account, date: date, amount: amount,
                    payeeId: payee, payeeName: payee, categoryId: category,
                    categoryName: categories.first { $0.id == category }?.name,
                    notes: notes, cleared: true, reconciled: false, transferId: nil,
                    isParent: false, parentId: nil, tombstone: false, sortOrder: nil, importedPayee: nil, schedule: schedule,
                    startingBalanceFlag: startingBalance, transferAcct: transferTo)
    }

    private func budget(_ id: String, _ name: String, budgeted: Int, spent: Int, carryover: Int = 0) -> CategoryBudget {
        CategoryBudget(month: "2026-12", categoryId: id, categoryName: name, groupId: "g", groupName: "G",
                       groupSortOrder: 0, categorySortOrder: 0, budgeted: budgeted, spent: spent,
                       available: budgeted + spent + carryover, carryover: carryover)
    }

    private func schedule(_ id: String, _ account: String, transferTo: String? = nil, _ amount: Int, _ days: [Int]) -> InsightsSchedule {
        InsightsSchedule(id: id, accountId: account, transferAccountId: transferTo, amount: amount,
                         dates: days.map { today.adding(days: $0) })
    }

    private func engine(
        _ transactions: [Transaction], budget: [CategoryBudget] = [], schedules: [InsightsSchedule] = []
    ) -> InsightsEngine {
        InsightsEngine(data: InsightsData(
            transactions: transactions, accounts: accounts, categories: categories,
            groupNames: ["g1": "Everyday", "g2": "Bills", "inc": "Income"],
            budget: budget, schedules: schedules, today: today
        ))
    }

    private func day(_ ymd: Int) -> DayDate {
        DayDate(yyyymmdd: ymd)!
    }

    @Test func periodsCoverMonthQuarterAndYearAgainstTheSameSpanBefore() {
        #expect(InsightsPeriod.thisMonth.range(today: today) == day(20_261_201)...today)
        #expect(InsightsPeriod.thisMonth.previous(today: today) == day(20_261_101)...day(20_261_115))
        #expect(InsightsPeriod.lastThreeMonths.range(today: today) == day(20_261_001)...today)
        #expect(InsightsPeriod.lastThreeMonths.previous(today: today) == day(20_260_701)...day(20_260_915))
        #expect(InsightsPeriod.yearToDate.range(today: today) == day(20_260_101)...today)
        #expect(InsightsPeriod.yearToDate.previous(today: today) == day(20_250_101)...day(20_251_215))
    }

    @Test func monthsFollowTheMonthStartSetting() {
        var rule = MonthStartRule.calendarMonth
        rule.day = 25
        // Today, Dec 15, falls in the month that runs Nov 25 to Dec 24.
        #expect(InsightsPeriod.thisMonth.range(today: today, rule: rule) == day(20_261_125)...today)
        #expect(InsightsPeriod.thisMonth.previous(today: today, rule: rule) == day(20_261_025)...day(20_261_114))
        #expect(InsightsPeriod.lastThreeMonths.range(today: today, rule: rule) == day(20_260_925)...today)

        let e = InsightsEngine(data: InsightsData(
            transactions: [tx(20_261_124, -1000, "food"), tx(20_261_125, -2000, "food"), tx(20_261_226, -4000, "food")],
            accounts: accounts, categories: categories, today: today, monthStartRule: rule
        ))
        let trend = e.trend(categoryId: "food", count: 2)
        // Named after the month each starts in.
        #expect(trend.months.map(\.month) == [day(20_261_001), day(20_261_101)])
        #expect(trend.months.map(\.amount) == [1000, 2000])
        let heatmap = e.heatmap(month: today)
        #expect(heatmap.first?.date == day(20_261_125))
        #expect(heatmap.last?.date == day(20_261_224))
        #expect(heatmap.first?.amount == 2000)
        #expect(e.forecast().date == day(20_261_224))
    }

    @Test func cashFlowCountsIncomeAndNetSpendingButNotTransfersBetweenBudgetAccounts() throws {
        let e = engine([
            tx(20_261_201, 400_000, "pay"),
            tx(20_261_203, -10000, "food"),
            tx(20_261_204, 2000, "food"), // refund
            tx(20_261_205, -50000, transferTo: "card"), // card payment, inside scope
            tx(20_261_205, 50000, account: "card", transferTo: "chq"),
            tx(20_261_206, -30000, "rent", transferTo: "inv"), // categorized, leaves the budget
            tx(20_261_207, -20000, transferTo: "inv"), // uncategorized move off budget
            tx(20_261_208, 5000), // uncategorized money in
            tx(20_261_209, -1000, "food", account: "inv"), // off budget, out of scope
            tx(20_261_201, 999_999, startingBalance: true),
            tx(20_261_120, -7000, "food"), // previous month
        ])
        let flow = e.cashFlow(InsightsPeriod.thisMonth.range(today: today))
        #expect(flow.income == 405_000)
        #expect(flow.spent == 38000)
        #expect(flow.net == 367_000)
        let rate = try #require(flow.savingsRate)
        #expect(abs(rate - 367_000.0 / 405_000) < 1e-9)
        #expect(InsightsCashFlow(income: 0, spent: 100).savingsRate == nil)
    }

    @Test func aSavedReportNarrowsToItsAccountsAndCategories() {
        let e = engine([
            tx(20_261_202, -5000, "food", payee: "Market"),
            tx(20_261_203, -2000, "dine", payee: "Cafe"),
            tx(20_261_204, -300, "dine", account: "card", payee: "Bar"),
            tx(20_261_205, -700, "dine", account: "inv", payee: "Club"),
            tx(20_261_206, -900),
            tx(20_261_103, -1500, "dine", payee: "Cafe"),
        ])
        func spent(_ report: SavedReport) -> InsightsSpending? {
            guard case .spending(let spending) = e.result(for: report) else { return nil }
            return spending
        }
        let dining = spent(SavedReport(id: "r", type: .spending, categoryIds: ["dine"]))
        #expect(dining?.total == 2300)
        #expect(dining?.changes.isEmpty == true)
        #expect(spent(SavedReport(id: "r", type: .spending, accountIds: ["card", "inv"], comparePrevious: true))?.total == 1000)
        #expect(spent(SavedReport(id: "r", type: .spending, categoryIds: ["dine"], comparePrevious: true))?.changes.first?.delta == 800)
        guard case .payees(let payees) = e.result(for: SavedReport(id: "r", type: .topPayees, categoryIds: ["dine"])) else {
            Issue.record("no payees")
            return
        }
        #expect(payees.map(\.name) == ["Cafe", "Bar"])
        #expect(e.result(for: SavedReport(id: "r", type: nil)) == nil)
    }

    @Test func savedNetWorthTrendAndForecastFollowTheirSetup() {
        let e = engine([tx(20_261_202, -5000, "food"), tx(20_261_203, -2000, "dine")],
                       schedules: [schedule("s", "card", -1000, [2]), schedule("t", "chq", -4000, [3])])
        guard case .netWorth(let all) = e.result(for: SavedReport(id: "r", type: .netWorth)),
              case .netWorth(let card) = e.result(for: SavedReport(id: "r", type: .netWorth, accountIds: ["card"])),
              case .trend(let trend) = e.result(for: SavedReport(id: "r", type: .categoryTrend, categoryIds: ["dine", "food"])),
              case .forecast(let forecast) = e.result(for: SavedReport(id: "r", type: .balanceForecast, accountIds: ["card"])) else {
            Issue.record("wrong result")
            return
        }
        #expect(all.total == 412_000 - 129_000 + 2_240_000)
        #expect(card.total == -129_000)
        #expect(card.accounts.map(\.id) == ["card"])
        // Only the first category is the trend's.
        #expect(trend.months.last?.amount == 2000)
        #expect(forecast.end == -130_000)
    }

    @Test func overviewComparesDailySpendingAndListsSixMonths() {
        let o = engine([tx(20_261_210, -15000, "food"), tx(20_261_110, -30000, "food")]).overview(.thisMonth)
        #expect(o.dailyAverage == 1000)
        #expect(o.previousDailyAverage == 2000)
        #expect(o.months.map(\.month.month) == Array(7...12))
        #expect(o.months.last?.flow.spent == 15000)
    }

    @Test func budgetPaceFlagsCategoriesOverOrOnPaceToGoOver() {
        let o = engine(
            [
                tx(20_261_202, -6000, "dine"), tx(20_261_206, -6000, "dine"), tx(20_261_210, -6800, "dine"),
                tx(20_261_203, -10000, "food"), tx(20_261_208, -10000, "food"), tx(20_261_212, -100, "food"),
                tx(20_261_201, -120_000, "rent"),
            ],
            budget: [
                budget("food", "Groceries", budgeted: 60000, spent: -20100),
                budget("dine", "Dining", budgeted: 20000, spent: -18800),
                budget("rent", "Housing", budgeted: 100_000, spent: -120_000),
                budget("none", "Nothing budgeted", budgeted: 0, spent: -5000),
            ]
        ).overview(.thisMonth)
        #expect(o.pace.map(\.name) == ["Housing", "Dining", "Groceries"])
        #expect(o.pace.map(\.transactions) == [1, 3, 3])
        #expect(o.insights.contains(.overspent(categoryId: "rent", name: "Housing", over: 20000)))
        // 18,800 in 15 days crosses 20,000 on day 16; 31 days project 38,853.
        #expect(o.insights.contains(.onPaceToOverspend(categoryId: "dine", name: "Dining", date: day(20_261_216), over: 18853)))
        let groceriesFlagged = o.insights.contains {
            if case .onPaceToOverspend(_, "Groceries", _, _) = $0 {
                true
            } else {
                false
            }
        }
        #expect(!groceriesFlagged)
        // Dining has 1,200 left but spends 20,053 more by month end at this pace.
        let topUps = o.pace.map { $0.topUp(dayOfMonth: o.dayOfMonth, daysInMonth: o.daysInMonth) }
        #expect(topUps == [0, 18853, 0])
        #expect(o.pace.first?.available == -20000)
    }

    @Test func paceFollowsABudgetThatStartsOnPayday() {
        // Today is Dec 15, so with day 25 the budget month runs Nov 25 - Dec 24.
        var data = InsightsData(
            transactions: [tx(20_261_124, -9000, "dine"), tx(20_261_125, -5000, "dine"), tx(20_261_201, -5000, "dine"),
                           tx(20_261_210, -5000, "dine")],
            accounts: accounts, categories: categories,
            budget: [budget("dine", "Dining", budgeted: 20000, spent: -15000)], today: today
        )
        data.budgetMonths = BudgetMonths(
            followsMonthStart: "true", monthStart: #"{"day":25,"adjustment":"none","weekend":["sat","sun"]}"#
        )
        let o = InsightsEngine(data: data).overview(.thisMonth)
        #expect(o.dayOfMonth == 21)
        #expect(o.daysInMonth == 30)
        #expect(o.pace.map(\.transactions) == [3])
        // 15,000 in 21 days uses up 20,000 on day 28, Dec 22; 30 days project 21,428.
        #expect(o.insights.contains(.onPaceToOverspend(categoryId: "dine", name: "Dining", date: day(20_261_222), over: 1428)))
    }

    @Test func aBillPaidInFullEarlyIsNotOnPaceToGoOver() {
        let o = engine(
            [tx(20_261_201, -110_000, "rent"), tx(20_261_203, -2500, "dine")],
            budget: [budget("rent", "Housing", budgeted: 110_000, spent: -110_000),
                     budget("dine", "Dining", budgeted: 3000, spent: -2500)]
        ).overview(.thisMonth)
        let flagged = o.insights.contains {
            switch $0 {
            case .onPaceToOverspend, .overspent: true
            default: false
            }
        }
        #expect(!flagged)
        let everyday = o.pace.filter(\.isEveryday)
        #expect(everyday.isEmpty)
    }

    @Test func schedulesDueThisWeekAreSummedAsMoneyOut() {
        let o = engine([], schedules: [
            schedule("Phone", "chq", -4197, [2]),
            schedule("Streaming", "card", -1500, [6, 36]),
            schedule("Later", "chq", -9000, [7]),
            schedule("Card payment", "chq", transferTo: "card", -50000, [1]),
        ]).overview(.thisMonth)
        #expect(o.insights.contains(.schedulesDue(count: 2, out: 5697)))
    }

    @Test func spendingGroupsWithSharesAndChanges() throws {
        let e = engine([
            tx(20_261_202, -30000, "rent", payee: "Landlord"),
            tx(20_261_203, -6000, "food", payee: "Market", notes: "weekly #home"),
            tx(20_261_204, -4000, "dine", account: "card", payee: "Cafe", notes: "#work #home"),
            tx(20_261_110, -1000, "dine", payee: "Cafe"),
            tx(20_261_110, -20000, "food", payee: "Market"),
        ])
        let byCategory = e.spending(.thisMonth, by: .category)
        #expect(byCategory.total == 40000)
        #expect(byCategory.slices.map(\.name) == ["Housing", "Groceries", "Dining"])
        let largest = try #require(byCategory.slices.first)
        #expect(abs(largest.share - 0.75) < 1e-9)
        #expect(byCategory.changes.map(\.name) == ["Housing", "Groceries", "Dining"])
        #expect(byCategory.changes.map(\.delta) == [30000, -14000, 3000])

        #expect(e.spending(.thisMonth, by: .group).slices.map(\.name) == ["Bills", "Everyday"])
        #expect(e.spending(.thisMonth, by: .group).slices.map(\.amount) == [30000, 10000])
        #expect(e.spending(.thisMonth, by: .payee).slices.first?.name == "Landlord")
        #expect(e.spending(.thisMonth, by: .tag).slices.map(\.id) == [InsightsEngine.untagged, "tag:#home", "tag:#home + #work"])
        #expect(e.spending(.thisMonth, by: .tag).slices.map(\.name) == ["", "#home", "#home + #work"])
        #expect(e.spending(.thisMonth, by: .account).slices.map(\.name) == ["Chequing", "Credit card"])
        #expect(e.spending(.thisMonth, by: .account).slices.map(\.amount) == [36000, 4000])
    }

    @Test func trendHeatmapAndTopPayees() {
        let e = engine([
            tx(20_261_201, -1000, "food", payee: "Market"),
            tx(20_261_201, -2000, "food", payee: "Market"),
            tx(20_261_201, 50000, "pay"),
            tx(20_261_205, -500, "dine", payee: "Cafe"),
            tx(20_260_105, -12000, "food", payee: "Market"),
            tx(20_251_205, -99000, "food"), // 13 months ago, outside the trend
        ])
        let trend = e.trend(categoryId: "food")
        #expect(trend.months.count == 12)
        #expect(trend.months.first?.month == day(20_260_101))
        #expect(trend.months.first?.amount == 12000)
        #expect(trend.months.last?.amount == 3000)
        #expect(trend.average == 1250)
        #expect(e.trendCategories().map(\.id) == ["food", "dine"])

        let days = e.heatmap(month: today)
        #expect(days.count == 31)
        #expect(days[0].amount == 3000)
        #expect(days[0].income == 50000)
        #expect(days[0].transactionIds.count == 3)
        #expect(days[4].amount == 500)
        #expect(days[20].amount == 0)

        #expect(e.topPayees(.thisMonth).map(\.name) == ["Market", "Cafe"])
    }

    @Test func accountsFoldIntoTheirGroupsOrOnAndOffBudget() {
        let names = (other: "Other", onBudget: "On", offBudget: "Off")
        let balances = engine([]).netWorth().accounts + [
            InsightsAccountBalance(id: "empty", name: "Empty", balance: 0, offBudget: false),
        ]
        // No groups in use: on and off budget, empty accounts left out.
        let plain = InsightsAccountGroup.grouping(balances, accounts: accounts, groups: [], names: names)
        #expect(plain.map(\.id) == ["off", "on"])
        #expect(plain.map(\.total) == [2_240_000, 283_000])

        var grouped = accounts
        grouped[0].groupId = "cash"
        grouped[1].groupId = "cash"
        let groups = [AccountGroup(id: "cash", name: "Everyday", sortOrder: 0),
                      AccountGroup(id: "gone", name: "Gone", sortOrder: 1, tombstone: true)]
        let folded = InsightsAccountGroup.grouping(balances, accounts: grouped, groups: groups, names: names)
        #expect(folded.map(\.name) == ["Other", "Everyday"])
        #expect(folded.last?.accounts.map(\.id) == ["chq", "card"])
    }

    @Test func netWorthWalksBackFromTodaysBalances() {
        let nw = engine([
            tx(20_261_210, 100_000, "pay"),
            tx(20_261_105, -50000, "rent"),
            tx(20_260_920, 10000, "pay", account: "inv"),
        ]).netWorth()
        #expect(nw.total == 2_523_000)
        #expect(nw.months.last?.amount == 2_523_000)
        #expect(nw.months[10].amount == 2_423_000) // end of November
        #expect(nw.months[9].amount == 2_473_000) // end of October
        // Since 15 September: +1,000.00, -500.00 and +100.00.
        #expect(nw.quarterChange == 60000)
        #expect(nw.assets == 2_652_000)
        #expect(nw.debts == -129_000)
        #expect(nw.accounts.map(\.name) == ["Investments", "Chequing", "Credit card"])
    }

    @Test func forecastAddsScheduledOccurrencesToTheEndOfTheMonth() {
        let f = engine([], schedules: [
            schedule("Rent", "chq", -100_000, [1]),
            schedule("Salary", "chq", 200_000, [10, 40]),
            schedule("Card payment", "chq", transferTo: "card", -50000, [3]),
            schedule("To investments", "chq", transferTo: "inv", -10000, [5]),
            schedule("Missed", "chq", -1, [-1]),
        ]).forecast()
        #expect(f.date == day(20_261_231))
        #expect(f.start == 283_000)
        #expect(f.end == 373_000)
        #expect(f.low == 173_000)
    }

    @Test func anOccurrenceEnteredAheadOfItsDayIsNotCountedAgain() {
        // Rent due tomorrow is already in the register, and so in the balance.
        let e = engine([tx(20_261_216, -100_000, "rent", schedule: "Rent")], schedules: [
            schedule("Rent", "chq", -100_000, [1]),
            schedule("Phone", "chq", -4000, [2]),
        ])
        #expect(e.forecast().end == 279_000)
        #expect(e.overview(.thisMonth).insights.contains(.schedulesDue(count: 1, out: 4000)))
    }

    /// Money carried in counts, so Insights calls a category over only when
    /// the Budget tab does, and offers a top-up whenever it warns.
    @Test func paceCountsMoneyCarriedIntoTheMonth() {
        let dining = [tx(20_261_202, -4000, "dine"), tx(20_261_206, -4000, "dine"), tx(20_261_210, -4000, "dine")]
        let ahead = engine(dining, budget: [budget("dine", "Dining", budgeted: 10000, spent: -12000, carryover: 50000)])
            .overview(.thisMonth)
        #expect(ahead.pace.map(\.isOver) == [false])
        #expect(ahead.pace.map { $0.topUp(dayOfMonth: 15, daysInMonth: 31) } == [0])
        #expect(ahead.insights.allSatisfy { $0.categoryId == nil })

        let behind = engine(dining, budget: [budget("dine", "Dining", budgeted: 20000, spent: -12000, carryover: -9000)])
            .overview(.thisMonth)
        #expect(behind.insights.contains(.overspent(categoryId: "dine", name: "Dining", over: 1000)))
    }
}
