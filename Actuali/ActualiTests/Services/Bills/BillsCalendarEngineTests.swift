import Foundation
import Testing
@testable import Actuali

struct BillsCalendarEngineTests {
    @Test func leadingEmptyDaysAndMonthDayCount() {
        // September 1, 2026 is Tuesday: offset 2 for Sunday, 1 for Monday.
        #expect(BillsCalendarEngine.leadingEmptyDays(year: 2026, month: 9, firstDayOfWeekIdx: 0) == 2)
        #expect(BillsCalendarEngine.leadingEmptyDays(year: 2026, month: 9, firstDayOfWeekIdx: 1) == 1)

        #expect(BillsCalendarEngine.leadingEmptyDays(year: 2026, month: 2, firstDayOfWeekIdx: 0) == 0) // Sunday
        #expect(BillsCalendarEngine.leadingEmptyDays(year: 2026, month: 2, firstDayOfWeekIdx: 1) == 6)
        #expect(BillsCalendarEngine.leadingEmptyDays(year: 2026, month: 10, firstDayOfWeekIdx: 0) == 4) // Thursday
        #expect(BillsCalendarEngine.leadingEmptyDays(year: 2026, month: 10, firstDayOfWeekIdx: 1) == 3)

        // Out-of-range indices fall back to Sunday, matching the Reports calendar.
        #expect(BillsCalendarEngine.leadingEmptyDays(year: 2026, month: 9, firstDayOfWeekIdx: 7) == 2)
        #expect(BillsCalendarEngine.leadingEmptyDays(year: 2026, month: 9, firstDayOfWeekIdx: -1) == 2)

        let days = BillsCalendarEngine.daysInMonth(year: 2026, month: 9)
        #expect(days.count == 30)
        #expect(days.first?.yyyymmdd == 20_260_901)
        #expect(days.last?.yyyymmdd == 20_260_930)
    }

    @Test func gridOffsetAndWeekdaySymbolsUseTheSameWeekStart() {
        let locale = Locale(identifier: "en_US")

        let sundayStart = 0
        #expect(BillsCalendarEngine.leadingEmptyDays(year: 2026, month: 9, firstDayOfWeekIdx: sundayStart) == 2)
        #expect(CalendarWidgetFormatting.weekdaySymbols(locale: locale, firstDayOfWeekIdx: sundayStart) == ["S", "M", "T", "W", "T", "F", "S"])

        let mondayStart = 1
        #expect(BillsCalendarEngine.leadingEmptyDays(year: 2026, month: 9, firstDayOfWeekIdx: mondayStart) == 1)
        #expect(CalendarWidgetFormatting.weekdaySymbols(locale: locale, firstDayOfWeekIdx: mondayStart) == ["M", "T", "W", "T", "F", "S", "S"])
    }

    @Test func relativeDueTextFormatting() {
        let today = DayDate(year: 2026, month: 9, day: 4)

        #expect(BillsCalendarEngine.relativeDueText(for: DayDate(year: 2026, month: 9, day: 4), today: today, status: .due) == "Due today")
        #expect(BillsCalendarEngine.relativeDueText(for: DayDate(year: 2026, month: 9, day: 5), today: today, status: .upcoming) == "Due tomorrow")
        #expect(BillsCalendarEngine.relativeDueText(for: DayDate(year: 2026, month: 9, day: 7), today: today, status: .upcoming) == "Due in 3 days")
        #expect(BillsCalendarEngine.relativeDueText(for: DayDate(year: 2026, month: 9, day: 3), today: today, status: .missed) == "Overdue by 1 day")
        #expect(BillsCalendarEngine.relativeDueText(for: DayDate(year: 2026, month: 9, day: 1), today: today, status: .missed) == "Overdue by 3 days")
        #expect(BillsCalendarEngine.relativeDueText(for: DayDate(year: 2026, month: 9, day: 4), today: today, status: .paid) == "Paid")
    }

    @Test func projectsSchedulesIntoMonthOccurrences() {
        let today = DayDate(year: 2026, month: 9, day: 4)

        let monthlyConfig = RecurConfig(
            frequency: .monthly,
            start: DayDate(year: 2026, month: 1, day: 15)
        )

        let recurringSchedule = ScheduleSummary(
            id: "sch-1",
            name: "Internet Bill",
            nextDate: DayDate(year: 2026, month: 9, day: 15),
            amount: .fixed(-7500),
            amountOp: .isExactly,
            dateCondition: .recurring(monthlyConfig),
            postsTransaction: true,
            completed: false,
            isCustom: false
        )

        let fixedSchedule = ScheduleSummary(
            id: "sch-2",
            name: "Annual Domain",
            nextDate: DayDate(year: 2026, month: 9, day: 22),
            amount: .fixed(-2000),
            amountOp: .isExactly,
            dateCondition: .fixed(DayDate(year: 2026, month: 9, day: 22)),
            postsTransaction: false,
            completed: false,
            isCustom: false
        )

        let items = BillsCalendarEngine.itemsForSchedules(
            schedules: [recurringSchedule, fixedSchedule],
            statuses: ["sch-1": .upcoming, "sch-2": .upcoming],
            accounts: [],
            payees: [],
            categoryGroups: [],
            year: 2026,
            month: 9,
            today: today
        )

        #expect(items.count == 2)
        #expect(items[0].title == "Internet Bill")
        #expect(items[0].date == DayDate(year: 2026, month: 9, day: 15))
        #expect(items[0].amount == -7500)
        #expect(items[0].relativeDueText == "Due in 11 days")

        #expect(items[1].title == "Annual Domain")
        #expect(items[1].date == DayDate(year: 2026, month: 9, day: 22))
        #expect(items[1].amount == -2000)
    }

    @Test func computesSummaryTotalsAndFilter() {
        let item1 = BillCalendarItem(
            id: "1",
            date: DayDate(year: 2026, month: 9, day: 7),
            title: "Utility",
            amount: -12500,
            categoryName: "Bills",
            accountName: "Checking",
            status: .upcoming,
            kind: .schedule(ScheduleSummary(
                id: "1",
                amountOp: .isExactly,
                postsTransaction: true,
                completed: false,
                isCustom: false
            )),
            relativeDueText: "Due in 3 days"
        )

        let item2 = BillCalendarItem(
            id: "2",
            date: DayDate(year: 2026, month: 9, day: 1),
            title: "Gym",
            amount: -5000,
            categoryName: "Fitness",
            accountName: "Checking",
            status: .missed,
            kind: .schedule(ScheduleSummary(
                id: "2",
                amountOp: .isExactly,
                postsTransaction: true,
                completed: false,
                isCustom: false
            )),
            relativeDueText: "Overdue by 3 days"
        )

        let item3 = BillCalendarItem(
            id: "3",
            date: DayDate(year: 2026, month: 9, day: 3),
            title: "Streaming",
            amount: -1500,
            categoryName: "Entertainment",
            accountName: "Checking",
            status: .paid,
            kind: .schedule(ScheduleSummary(
                id: "3",
                amountOp: .isExactly,
                postsTransaction: true,
                completed: false,
                isCustom: false
            )),
            relativeDueText: "Paid"
        )

        let summary = BillsCalendarEngine.summarize(items: [item1, item2, item3])
        #expect(summary.upcomingBills == 12500)
        #expect(summary.overdueTotal == 5000)
        #expect(summary.paidTotal == 1500)
        #expect(summary.clearedCount == 1)
        #expect(summary.totalCount == 3)

        let upcomingOnly = BillsCalendarEngine.filter(items: [item1, item2, item3], filter: .upcoming, selectedDate: nil)
        #expect(upcomingOnly.map(\.id) == ["1"])

        let overdueOnly = BillsCalendarEngine.filter(items: [item1, item2, item3], filter: .overdue, selectedDate: nil)
        #expect(overdueOnly.map(\.id) == ["2"])

        let paidOnly = BillsCalendarEngine.filter(items: [item1, item2, item3], filter: .paid, selectedDate: nil)
        #expect(paidOnly.map(\.id) == ["3"])

        let dateFilter = BillsCalendarEngine.filter(items: [item1, item2, item3], filter: .all, selectedDate: DayDate(year: 2026, month: 9, day: 7))
        #expect(dateFilter.map(\.id) == ["1"])
    }

    @Test func summarizeSeparatesUpcomingBillsAndIncomeAndCalculatesNet() {
        let bill1 = BillCalendarItem(
            id: "b1",
            date: DayDate(year: 2026, month: 10, day: 5),
            title: "Rent",
            amount: -5000,
            categoryName: "Housing",
            accountName: "Checking",
            status: .upcoming,
            kind: .creditCard,
            relativeDueText: "Due in 3 days"
        )
        let bill2 = BillCalendarItem(
            id: "b2",
            date: DayDate(year: 2026, month: 10, day: 10),
            title: "Electric",
            amount: -5000,
            categoryName: "Utilities",
            accountName: "Checking",
            status: .due,
            kind: .creditCard,
            relativeDueText: "Due today"
        )
        let bill3 = BillCalendarItem(
            id: "b3",
            date: DayDate(year: 2026, month: 10, day: 15),
            title: "Internet",
            amount: -5000,
            categoryName: "Utilities",
            accountName: "Checking",
            status: .scheduled,
            kind: .creditCard,
            relativeDueText: "Due in 10 days"
        )
        let deposit = BillCalendarItem(
            id: "d1",
            date: DayDate(year: 2026, month: 10, day: 12),
            title: "Paycheck",
            amount: 6000, // positive deposit: +60.00 €
            categoryName: "Income",
            accountName: "Checking",
            status: .upcoming,
            kind: .creditCard,
            relativeDueText: "Due in 7 days"
        )
        let missedDeposit = BillCalendarItem(
            id: "d2",
            date: DayDate(year: 2026, month: 10, day: 1),
            title: "Late Payment from Friend",
            amount: 3000,
            categoryName: "Income",
            accountName: "Checking",
            status: .missed,
            kind: .creditCard,
            relativeDueText: "Overdue"
        )
        let completedDeposit = BillCalendarItem(
            id: "d3",
            date: DayDate(year: 2026, month: 10, day: 2),
            title: "Bonus",
            amount: 5000,
            categoryName: "Income",
            accountName: "Checking",
            status: .paid,
            kind: .creditCard,
            relativeDueText: "Paid"
        )

        let summary = BillsCalendarEngine.summarize(items: [bill1, bill2, bill3, deposit, missedDeposit, completedDeposit])
        // Bills only (150 €)
        #expect(summary.upcomingBills == 15000)
        // Income only (+60 €)
        #expect(summary.upcomingIncome == 6000)
        // Net needed (150 € - 60 € = 90 €)
        #expect(summary.upcomingNet == 9000)
        // Income above bills is a surplus, i.e. a negative net — the sign the
        // summary strip and popover use to pick "+" and "Net Surplus".
        #expect(BillsCalendarEngine.summarize(items: [deposit]).upcomingNet == -6000)
        // Missed deposit should NOT add to overdue liabilities
        #expect(summary.overdueTotal == 0)
        // Completed deposit counts toward cleared items count, but does NOT add to paid bills total
        #expect(summary.paidTotal == 0)
        #expect(summary.clearedCount == 1)
        #expect(summary.totalCount == 6)
    }

    @Test func projectsCreditCardBillsIntoMonth() {
        let today = DayDate(year: 2026, month: 9, day: 4)
        let account = Account(
            id: "acc-cc",
            name: "Amex Gold",
            type: .credit,
            offBudget: false,
            closed: false,
            sortOrder: 0,
            balance: -45000 // owes $450.00
        )
        // Statement day 15, due offset 15 days -> statement Aug 15 -> due Aug 30 (before today) -> next statement Sept 15 -> due Sept 30
        let cycle = CreditCardCycle(statementDay: 15, paymentDue: .daysAfter(15))

        let items = BillsCalendarEngine.itemsForCreditCards(
            accounts: [account],
            cycles: ["acc-cc": cycle],
            year: 2026,
            month: 9,
            today: today
        )

        #expect(items.count == 1)
        #expect(items[0].title == "Amex Gold")
        #expect(items[0].amount == -45000)
        #expect(items[0].date == DayDate(year: 2026, month: 9, day: 30))
        #expect(items[0].isCreditCard == true)
    }

    @Test func itemsForCreditCardsShowsPendingWhenUnclearPaymentCoversDue() {
        let account = Account(
            id: "acc-cc",
            name: "Amex Gold",
            type: .credit,
            offBudget: false,
            closed: false,
            sortOrder: 0,
            balance: 0
        )
        let cycle = CreditCardCycle(statementDay: 15, paymentDue: .daysAfter(15))
        let dueDate = DayDate(year: 2026, month: 9, day: 30)
        let dues: [String: [CreditCardCycle.StatementDue]] = [
            "acc-cc": [
                CreditCardCycle.StatementDue(
                    statementBalance: 45000,
                    paymentsSince: 0,
                    pendingPaymentsSince: 45000,
                    remainingDue: 45000,
                    dueDate: dueDate
                ),
            ],
        ]

        let items = BillsCalendarEngine.itemsForCreditCards(
            accounts: [account],
            cycles: ["acc-cc": cycle],
            statementDues: dues,
            year: 2026,
            month: 9,
            today: DayDate(year: 2026, month: 10, day: 2)
        )

        #expect(items.count == 1)
        #expect(items[0].status == .upcoming)
        #expect(items[0].relativeDueText == String(localized: "Pending"))
    }

    @Test func itemsForCreditCardsProjectsAnnualFeeOnlyWhenPositiveAndUnscheduled() {
        let account = Account(
            id: "acc-cc",
            name: "Sapphire",
            type: .credit,
            offBudget: false,
            closed: false,
            sortOrder: 0,
            balance: 0
        )
        let cycle = CreditCardCycle(statementDay: 15, paymentDue: .daysAfter(15))

        // Positive annual fee without linked schedule -> projected
        let feeConfig = CreditCardConfig(statementDay: 15, annualFee: 9500, annualFeeRenewalDate: 20_250_920)
        let feeItems = BillsCalendarEngine.itemsForCreditCards(
            accounts: [account],
            cycles: ["acc-cc": cycle],
            configs: ["acc-cc": feeConfig],
            year: 2026,
            month: 9,
            today: DayDate(year: 2026, month: 9, day: 1)
        )
        #expect(feeItems.contains { $0.id == "cc_fee_acc-cc_20260920" && $0.amount == -9500 })

        // Past renewal date -> no longer projected (left to card payment due item)
        let pastItems = BillsCalendarEngine.itemsForCreditCards(
            accounts: [account],
            cycles: ["acc-cc": cycle],
            configs: ["acc-cc": feeConfig],
            year: 2026,
            month: 9,
            today: DayDate(year: 2026, month: 9, day: 21)
        )
        #expect(!pastItems.contains { $0.id.hasPrefix("cc_fee_") })

        // No Annual Fee (0) -> not projected
        let ltfConfig = CreditCardConfig(statementDay: 15, annualFee: 0, annualFeeRenewalDate: 20_250_920)
        let ltfItems = BillsCalendarEngine.itemsForCreditCards(
            accounts: [account],
            cycles: ["acc-cc": cycle],
            configs: ["acc-cc": ltfConfig],
            year: 2026,
            month: 9,
            today: DayDate(year: 2026, month: 9, day: 1)
        )
        #expect(!ltfItems.contains { $0.id.hasPrefix("cc_fee_") })

        // Linked schedule already active -> not duplicated
        let scheduledConfig = CreditCardConfig(
            statementDay: 15,
            annualFee: 9500,
            annualFeeRenewalDate: 20_250_920,
            annualFeeScheduleId: "sch-fee"
        )
        var linked = ScheduleSummary(
            id: "sch-fee", accountId: account.id, amountOp: .isExactly,
            postsTransaction: true, completed: false, isCustom: false
        )
        let scheduledItems = BillsCalendarEngine.itemsForCreditCards(
            accounts: [account],
            cycles: ["acc-cc": cycle],
            configs: ["acc-cc": scheduledConfig],
            schedules: [linked],
            year: 2026,
            month: 9,
            today: DayDate(year: 2026, month: 9, day: 1)
        )
        #expect(!scheduledItems.contains { $0.id.hasPrefix("cc_fee_") })

        linked.completed = true
        let completedItems = BillsCalendarEngine.itemsForCreditCards(
            accounts: [account], cycles: [account.id: cycle], configs: [account.id: scheduledConfig],
            schedules: [linked], year: 2026, month: 9, today: DayDate(year: 2026, month: 9, day: 20)
        )
        #expect(completedItems.contains { $0.id == "cc_fee_acc-cc_20260920" && $0.status == .due })
    }

    @Test func skipWeekendAndBeforeSolveModeDoesNotLoopInfinitely() {
        // September 6, 2026 is Sunday.
        // With skipWeekend: true and weekendSolveMode: "before", the occurrence shifts to Friday, Sept 4.
        let config = RecurConfig(
            frequency: .monthly,
            start: DayDate(year: 2026, month: 9, day: 6),
            skipWeekend: true,
            weekendSolveMode: "before"
        )
        let schedule = ScheduleSummary(
            id: "sch-weekend",
            name: "Weekend Bill",
            nextDate: DayDate(year: 2026, month: 9, day: 4),
            amount: .fixed(-5000),
            amountOp: .isExactly,
            dateCondition: .recurring(config),
            postsTransaction: true,
            completed: false,
            isCustom: false
        )

        let items = BillsCalendarEngine.itemsForSchedules(
            schedules: [schedule],
            statuses: ["sch-weekend": .upcoming],
            accounts: [],
            payees: [],
            categoryGroups: [],
            year: 2026,
            month: 9,
            today: DayDate(year: 2026, month: 9, day: 1)
        )

        #expect(items.count == 1)
        #expect(items[0].date == DayDate(year: 2026, month: 9, day: 4))
    }

    @Test func exhaustedBoundedRecurrenceTerminates() {
        // Bounded recurrence that ran out after 1 occurrence in August 2026.
        let config = RecurConfig(
            frequency: .monthly,
            start: DayDate(year: 2026, month: 8, day: 10),
            endMode: "after_n_occurrences",
            endOccurrences: 1
        )
        let schedule = ScheduleSummary(
            id: "sch-bounded",
            name: "Trial Subscription",
            nextDate: DayDate(year: 2026, month: 8, day: 10),
            amount: .fixed(-1000),
            amountOp: .isExactly,
            dateCondition: .recurring(config),
            postsTransaction: true,
            completed: false,
            isCustom: false
        )

        let items = BillsCalendarEngine.itemsForSchedules(
            schedules: [schedule],
            statuses: [:],
            accounts: [],
            payees: [],
            categoryGroups: [],
            year: 2026,
            month: 9,
            today: DayDate(year: 2026, month: 9, day: 1)
        )

        #expect(items.isEmpty)
    }

    @Test func recurringScheduleProjectsInPastMonth() {
        let monthlyConfig = RecurConfig(
            frequency: .monthly,
            start: DayDate(year: 2026, month: 1, day: 15)
        )
        let schedule = ScheduleSummary(
            id: "sch-history",
            name: "Cloud Storage",
            nextDate: DayDate(year: 2026, month: 9, day: 15),
            amount: .fixed(-999),
            amountOp: .isExactly,
            dateCondition: .recurring(monthlyConfig),
            postsTransaction: true,
            completed: false,
            isCustom: false
        )

        // Viewing August 2026 even though nextDate is in September 2026
        let items = BillsCalendarEngine.itemsForSchedules(
            schedules: [schedule],
            statuses: [:],
            accounts: [],
            payees: [],
            categoryGroups: [],
            year: 2026,
            month: 8,
            today: DayDate(year: 2026, month: 9, day: 4)
        )

        #expect(items.count == 1)
        #expect(items[0].date == DayDate(year: 2026, month: 8, day: 15))
        #expect(items[0].status == .missed)
    }

    @Test func paidHistoricalOccurrenceKeepsItsPaidStatus() {
        let config = RecurConfig(
            frequency: .monthly,
            start: DayDate(year: 2026, month: 8, day: 15)
        )
        let schedule = ScheduleSummary(
            id: "sch-paid-history",
            name: "Cloud Storage",
            nextDate: DayDate(year: 2026, month: 9, day: 15),
            amount: .fixed(-999),
            amountOp: .isExactly,
            dateCondition: .recurring(config),
            postsTransaction: true,
            completed: false,
            isCustom: false
        )

        let items = BillsCalendarEngine.itemsForSchedules(
            schedules: [schedule],
            statuses: [:],
            paymentDates: ["sch-paid-history": [DayDate(year: 2026, month: 8, day: 15)]],
            accounts: [],
            payees: [],
            categoryGroups: [],
            year: 2026,
            month: 8,
            today: DayDate(year: 2026, month: 9, day: 4)
        )

        #expect(items.map(\.status) == [.paid])
    }

    @Test func approximateHistoricalOccurrenceAcceptsAnEarlyPayment() {
        let config = RecurConfig(frequency: .monthly, start: DayDate(year: 2026, month: 8, day: 15))
        let schedule = ScheduleSummary(
            id: "sch-early-payment",
            nextDate: DayDate(year: 2026, month: 9, day: 15),
            amountOp: .isExactly,
            dateOp: "isapprox",
            dateCondition: .recurring(config),
            postsTransaction: false,
            completed: false,
            isCustom: false
        )

        let items = BillsCalendarEngine.itemsForSchedules(
            schedules: [schedule], statuses: [:],
            paymentDates: ["sch-early-payment": [DayDate(year: 2026, month: 8, day: 13)]],
            accounts: [], payees: [], categoryGroups: [], year: 2026, month: 8,
            today: DayDate(year: 2026, month: 9, day: 4)
        )

        #expect(items.map(\.status) == [.paid])
    }

    @Test func historicalOccurrenceAcceptsALatePaymentBeforeTheNextOccurrence() {
        let config = RecurConfig(frequency: .monthly, start: DayDate(year: 2026, month: 8, day: 15))
        let schedule = ScheduleSummary(
            id: "sch-late-payment",
            nextDate: DayDate(year: 2026, month: 9, day: 15),
            amountOp: .isExactly,
            dateCondition: .recurring(config),
            postsTransaction: true,
            completed: false,
            isCustom: false
        )

        let items = BillsCalendarEngine.itemsForSchedules(
            schedules: [schedule], statuses: [:],
            paymentDates: ["sch-late-payment": [DayDate(year: 2026, month: 8, day: 20)]],
            accounts: [], payees: [], categoryGroups: [], year: 2026, month: 8,
            today: DayDate(year: 2026, month: 9, day: 4)
        )

        #expect(items.map(\.status) == [.paid])
    }

    @Test func accountFilterScopesSchedulesAndCardBillsByAccount() {
        let today = DayDate(year: 2026, month: 9, day: 4)
        let checking = Account(id: "acc-chk", name: "Checking", type: .checking, offBudget: false, closed: false, sortOrder: 0, balance: 0)
        let mortgage = Account(id: "acc-mtg", name: "Mortgage", type: .mortgage, offBudget: true, closed: false, sortOrder: 1, balance: 0)
        let card = Account(id: "acc-cc", name: "Amex", type: .credit, offBudget: false, closed: false, sortOrder: 2, balance: -45000)
        let accounts = [checking, mortgage, card]

        func schedule(_ id: String, accountId: String?) -> ScheduleSummary {
            ScheduleSummary(
                id: id, nextDate: DayDate(year: 2026, month: 9, day: 20), accountId: accountId,
                amountOp: .isExactly, dateCondition: .fixed(DayDate(year: 2026, month: 9, day: 20)),
                postsTransaction: true, completed: false, isCustom: false
            )
        }
        let scheduleItems = BillsCalendarEngine.itemsForSchedules(
            schedules: [schedule("rent", accountId: "acc-chk"), schedule("loan", accountId: "acc-mtg"), schedule("orphan", accountId: nil), schedule("gone", accountId: "acc-deleted")],
            statuses: [:], accounts: accounts, payees: [], categoryGroups: [], year: 2026, month: 9, today: today
        )
        let cardItems = BillsCalendarEngine.itemsForCreditCards(
            accounts: accounts, cycles: ["acc-cc": CreditCardCycle(statementDay: 15, paymentDue: .daysAfter(15))],
            year: 2026, month: 9, today: today
        )
        let items = scheduleItems + cardItems

        func ids(_ filter: BillAccountFilter) -> Set<String> {
            Set(BillsCalendarEngine.filter(items: items, account: filter, accounts: accounts).map(\.id))
        }
        let cardId = cardItems[0].id
        #expect(ids(.all) == Set(items.map(\.id)))
        // No account, or an account that no longer exists, has no budget status: both scopes keep it.
        #expect(ids(.onBudget) == ["rent_20260920", "orphan_20260920", "gone_20260920", cardId])
        #expect(ids(.offBudget) == ["loan_20260920", "orphan_20260920", "gone_20260920"])
        #expect(ids(.account("acc-chk")) == ["rent_20260920"])
        #expect(ids(.account("acc-cc")) == [cardId])
    }

    @Test func accountFilterFallsBackToAllWhenItsAccountIsGone() {
        let checking = Account(id: "acc-chk", name: "Checking", type: .checking, offBudget: false, closed: false, sortOrder: 0, balance: 0)
        #expect(BillAccountFilter.account("acc-chk").resolved(in: [checking]) == .account("acc-chk"))
        #expect(BillAccountFilter.account("acc-chk").resolved(in: []) == .all)
        #expect(BillAccountFilter.offBudget.resolved(in: []) == .offBudget)
    }

    @Test func onlyTheCurrentOccurrenceAllowsScheduleActions() {
        let config = RecurConfig(
            frequency: .monthly,
            start: DayDate(year: 2026, month: 9, day: 15)
        )
        let schedule = ScheduleSummary(
            id: "sch-current",
            nextDate: DayDate(year: 2026, month: 9, day: 15),
            amountOp: .isExactly,
            dateCondition: .recurring(config),
            postsTransaction: true,
            completed: false,
            isCustom: false
        )

        let current = BillCalendarItem(
            id: "current", date: DayDate(year: 2026, month: 9, day: 15), title: "",
            amount: 0, categoryName: nil, accountName: nil, status: .upcoming,
            kind: .schedule(schedule), relativeDueText: ""
        )
        let future = BillCalendarItem(
            id: "future", date: DayDate(year: 2026, month: 10, day: 15), title: "",
            amount: 0, categoryName: nil, accountName: nil, status: .upcoming,
            kind: .schedule(schedule), relativeDueText: ""
        )

        #expect(current.isCurrentScheduleOccurrence)
        #expect(!future.isCurrentScheduleOccurrence)
    }

    @Test func creditCardCyclesProjectPerNavigatedMonth() {
        let today = DayDate(year: 2026, month: 9, day: 4)
        let account = Account(
            id: "acc-cc",
            name: "Visa Signature",
            type: .credit,
            offBudget: false,
            closed: false,
            sortOrder: 0,
            balance: -25000
        )
        let cycle = CreditCardCycle(statementDay: 15, paymentDue: .daysAfter(15))

        let augustItems = BillsCalendarEngine.itemsForCreditCards(
            accounts: [account],
            cycles: ["acc-cc": cycle],
            year: 2026,
            month: 8,
            today: today
        )
        #expect(augustItems.count == 1)
        #expect(augustItems[0].date == DayDate(year: 2026, month: 8, day: 30))
        #expect(augustItems[0].status == .missed)

        let octoberItems = BillsCalendarEngine.itemsForCreditCards(
            accounts: [account],
            cycles: ["acc-cc": cycle],
            year: 2026,
            month: 10,
            today: today
        )
        #expect(octoberItems.count == 1)
        #expect(octoberItems[0].date == DayDate(year: 2026, month: 10, day: 30))
        #expect(octoberItems[0].status == .upcoming)
    }

    @Test func autoPostingSalaryPaidOnLastDayOfPriorMonthIsPaid() {
        // Recurring salary on 1st, auto-posting enabled,
        // payment arrives on Aug 31 for Sep 1 occurrence.
        let config = RecurConfig(frequency: .monthly, start: DayDate(year: 2026, month: 1, day: 1))
        let schedule = ScheduleSummary(
            id: "sch-salary",
            name: "Monthly Salary",
            nextDate: DayDate(year: 2026, month: 9, day: 1),
            amount: .fixed(500_000),
            amountOp: .isApprox,
            dateOp: "isapprox",
            dateCondition: .recurring(config),
            postsTransaction: true,
            completed: false,
            isCustom: false
        )

        let items = BillsCalendarEngine.itemsForSchedules(
            schedules: [schedule],
            statuses: ["sch-salary": .paid],
            paymentDates: ["sch-salary": [DayDate(year: 2026, month: 8, day: 31)]],
            accounts: [],
            payees: [],
            categoryGroups: [],
            year: 2026,
            month: 9,
            today: DayDate(year: 2026, month: 9, day: 9)
        )

        #expect(items.count == 1)
        #expect(items[0].date == DayDate(year: 2026, month: 9, day: 1))
        #expect(items[0].status == .paid)
        #expect(items[0].relativeDueText == "Paid")
    }

    @Test func exactRentPaidEarlyInCurrentMonthIsPaid() {
        // Rent: monthly on 4th, exact date match, paid on Sep 1 (3 days early).
        let config = RecurConfig(frequency: .monthly, start: DayDate(year: 2026, month: 1, day: 4))
        let schedule = ScheduleSummary(
            id: "sch-rent",
            name: "Rent",
            nextDate: DayDate(year: 2026, month: 9, day: 4),
            amount: .fixed(-4_000_000),
            amountOp: .isExactly,
            dateOp: "is",
            dateCondition: .recurring(config),
            postsTransaction: false,
            completed: false,
            isCustom: false
        )

        let items = BillsCalendarEngine.itemsForSchedules(
            schedules: [schedule],
            statuses: ["sch-rent": .paid],
            paymentDates: ["sch-rent": [DayDate(year: 2026, month: 9, day: 1)]],
            accounts: [],
            payees: [],
            categoryGroups: [],
            year: 2026,
            month: 9,
            today: DayDate(year: 2026, month: 9, day: 9)
        )

        #expect(items.count == 1)
        #expect(items[0].date == DayDate(year: 2026, month: 9, day: 4))
        #expect(items[0].status == .paid)
        #expect(items[0].relativeDueText == "Paid")
    }

    @Test func advancedScheduleWithoutPaymentIsMissed() {
        let config = RecurConfig(frequency: .monthly, start: DayDate(year: 2026, month: 1, day: 1))
        let schedule = ScheduleSummary(
            id: "sch-skipped", nextDate: DayDate(year: 2026, month: 10, day: 1),
            amountOp: .isExactly, dateCondition: .recurring(config), postsTransaction: false,
            completed: false, isCustom: false
        )

        let items = BillsCalendarEngine.itemsForSchedules(
            schedules: [schedule], statuses: [schedule.id: .scheduled],
            accounts: [], payees: [], categoryGroups: [], year: 2026, month: 9,
            today: DayDate(year: 2026, month: 9, day: 9)
        )

        #expect(items.map(\.status) == [.missed])
    }

    @Test func lateWeeklyPaymentStaysWithCurrentOccurrence() {
        let config = RecurConfig(frequency: .weekly, start: DayDate(year: 2026, month: 9, day: 7))
        let schedule = ScheduleSummary(
            id: "sch-weekly", nextDate: DayDate(year: 2026, month: 9, day: 14),
            amountOp: .isExactly, dateCondition: .recurring(config), postsTransaction: true,
            completed: false, isCustom: false
        )

        let items = BillsCalendarEngine.itemsForSchedules(
            schedules: [schedule], statuses: [schedule.id: .upcoming],
            paymentDates: [schedule.id: [DayDate(year: 2026, month: 9, day: 12)]],
            accounts: [], payees: [], categoryGroups: [], year: 2026, month: 9,
            today: DayDate(year: 2026, month: 9, day: 13)
        )

        #expect(items[0].date == DayDate(year: 2026, month: 9, day: 7))
        #expect(items[0].status == .paid)
        #expect(items[1].date == DayDate(year: 2026, month: 9, day: 14))
        #expect(items[1].status == .upcoming)
    }

    @Test func creditCardsUseEachPendingStatementWhenDueDatesOverlap() {
        let today = DayDate(year: 2026, month: 2, day: 20)
        let account = Account(
            id: "acc-cc",
            name: "Visa Signature",
            type: .credit,
            offBudget: false,
            closed: false,
            sortOrder: 0,
            balance: -50000
        )
        let cycle = CreditCardCycle(statementDay: 15, paymentDue: .daysAfter(45))
        let paidJanuary = CreditCardCycle.StatementDue(
            statementBalance: 50000,
            paymentsSince: 50000,
            pendingPaymentsSince: 0,
            remainingDue: 0,
            dueDate: DayDate(year: 2026, month: 3, day: 1)
        )
        let unpaidFebruary = CreditCardCycle.StatementDue(
            statementBalance: 30000,
            paymentsSince: 0,
            pendingPaymentsSince: 0,
            remainingDue: 30000,
            dueDate: DayDate(year: 2026, month: 4, day: 1)
        )

        let marchItems = BillsCalendarEngine.itemsForCreditCards(
            accounts: [account],
            cycles: ["acc-cc": cycle],
            statementDues: ["acc-cc": [paidJanuary, unpaidFebruary]],
            year: 2026,
            month: 3,
            today: today
        )
        #expect(marchItems.count == 1)
        #expect(marchItems[0].status == .paid)
        #expect(marchItems[0].amount == -50000)
        #expect(marchItems[0].relativeDueText == "Paid")

        let aprilItems = BillsCalendarEngine.itemsForCreditCards(
            accounts: [account],
            cycles: ["acc-cc": cycle],
            statementDues: ["acc-cc": [paidJanuary, unpaidFebruary]],
            year: 2026,
            month: 4,
            today: today
        )
        #expect(aprilItems.count == 1)
        #expect(aprilItems[0].status == .upcoming)
        #expect(aprilItems[0].amount == -30000)
    }

    private func weekendBill(
        start: DayDate, patterns: [RecurConfig.Pattern] = [], mode: String, nextDate: DayDate? = nil
    ) -> ScheduleSummary {
        ScheduleSummary(
            id: "sch-1",
            name: "Rent",
            nextDate: nextDate,
            amount: .fixed(-1000),
            amountOp: .isExactly,
            dateCondition: .recurring(RecurConfig(
                frequency: .monthly, start: start, patterns: patterns,
                skipWeekend: true, weekendSolveMode: mode
            )),
            postsTransaction: false,
            completed: false,
            isCustom: false
        )
    }

    /// The month shows the dates that land in it after the weekend move, as
    /// loot-core `getOccurrencesBetween`.
    @Test(arguments: [
        // 1 February, 15 February and 1 March 2026 are Sundays.
        ("before", [1, 15], 2, [13, 27]),
        // 31 January and 28 February are Saturdays, so January's rent is due on 2 February.
        ("after", [31], 1, []),
        ("after", [31], 2, [2]),
        ("after", [31], 3, [2, 31]),
        ("before", [31], 1, [30]),
        ("before", [31], 2, [27]),
    ])
    func weekendMovedBillsShowInTheMonthTheyLandIn(mode: String, days: [Int], month: Int, expected: [Int]) {
        let schedule = weekendBill(
            start: DayDate(year: 2026, month: 1, day: 1),
            patterns: days.map { .init(type: "day", value: $0) },
            mode: mode
        )
        let items = BillsCalendarEngine.itemsForSchedules(
            schedules: [schedule], statuses: [:], accounts: [], payees: [], categoryGroups: [],
            year: 2026, month: month, today: DayDate(year: 2026, month: 1, day: 1)
        )
        #expect(items.map(\.date.day) == expected)
    }

    /// March's payment must not mark the weekend-moved February bill as paid.
    @Test func paymentForTheNextBillDoesNotCoverAWeekendMovedOne() {
        let schedule = weekendBill(
            start: DayDate(year: 2026, month: 1, day: 31), mode: "before",
            nextDate: DayDate(year: 2026, month: 4, day: 30)
        )
        let items = BillsCalendarEngine.itemsForSchedules(
            schedules: [schedule], statuses: [:], paymentDates: ["sch-1": [DayDate(year: 2026, month: 3, day: 31)]],
            accounts: [], payees: [], categoryGroups: [],
            year: 2026, month: 2, today: DayDate(year: 2026, month: 4, day: 15)
        )
        #expect(items.map(\.status) == [.missed])
    }
}
