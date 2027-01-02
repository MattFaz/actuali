import Foundation
import Testing
@testable import Actuali

struct ScheduleRegisterProjectionTests {
    private let today = DayDate(year: 2026, month: 10, day: 6)

    private func schedule(
        _ id: String,
        date: DayDate?,
        accountId: String? = "account-1",
        payeeId: String? = nil,
        amount: Int,
        completed: Bool = false,
        postsTransaction: Bool = true,
        sortOrder: Double? = nil,
        repeats: RecurConfig? = nil,
        customUpcomingLength: String? = nil
    ) -> ScheduleSummary {
        ScheduleSummary(
            id: id, name: id, ruleId: nil,
            nextDate: date, nextDateRowId: nil, baseNextDateTs: nil,
            accountId: accountId, payeeId: payeeId,
            amount: .fixed(amount), amountOp: .isExactly, dateOp: nil,
            dateCondition: repeats.map { .recurring($0) }, postsTransaction: postsTransaction, completed: completed,
            customUpcomingLength: customUpcomingLength, sortOrder: sortOrder, isCustom: false,
            conditionsJSON: nil, actionsJSON: nil
        )
    }

    @Test func accountEntriesAreDateOrderedAndCarryForwardProjectedBalances() {
        let schedules = [
            schedule("later", date: today.adding(days: 3), amount: -200),
            schedule("today-outflow", date: today, amount: -100, sortOrder: 2),
            schedule("tomorrow", date: today.adding(days: 1), amount: 500),
            schedule("today-inflow", date: today, amount: 50, sortOrder: 1),
            schedule("other-account", date: today, accountId: "account-2", amount: 1000),
            schedule("past", date: today.adding(days: -1), amount: 300),
            schedule("completed", date: today.adding(days: 1), amount: 300, completed: true),
            schedule("outside-upcoming-window", date: today.adding(days: 10), amount: 100),
            schedule("missing-date", date: nil, amount: 100),
        ]
        let statuses: [String: ScheduleStatus] = [
            "later": .upcoming,
            "today-outflow": .due,
            "tomorrow": .upcoming,
            "today-inflow": .due,
            "other-account": .due,
            "past": .missed,
            "completed": .completed,
            "outside-upcoming-window": .scheduled,
            "missing-date": .scheduled,
        ]

        let entries = ScheduleRegisterProjection.upcomingEntries(
            schedules: schedules,
            statuses: statuses,
            accountId: "account-1",
            activeAccountIds: ["account-1", "account-2"],
            startingBalance: 1000,
            today: today
        )

        #expect(entries.map(\.schedule.id) == ["later", "tomorrow", "today-outflow", "today-inflow", "past"])
        // Missed rows are display-only: no balance of their own, and none carried into later rows.
        #expect(entries.map(\.runningBalance) == [1250, 1450, 950, 1050, nil])
    }

    @Test func missedRecurringOccurrencesStayMissedAndOutOfTheBalance() {
        let start = today.adding(days: -14)
        let weekly = schedule("weekly", date: start, amount: -100, repeats: RecurConfig(frequency: .weekly, start: start))
        let statuses: [String: ScheduleStatus] = ["weekly": .missed]

        let entries = ScheduleRegisterProjection.upcomingEntries(
            schedules: [weekly],
            statuses: statuses,
            accountId: "account-1",
            activeAccountIds: ["account-1"],
            startingBalance: 1000,
            upcomingLength: "7",
            today: today
        )

        #expect(entries.map(\.date) == [7, 0, -7, -14].map { today.adding(days: $0) })
        #expect(entries.map(\.runningBalance) == [800, 900, nil, nil])
        // Upstream forceUpcoming only applies from today on, so past repeats keep the missed status.
        #expect(entries.map { $0.status(in: statuses, today: today) } == [.upcoming, .upcoming, .missed, .missed])
    }

    @Test func nonPostingSchedulesAreIncluded() {
        let schedules = [
            schedule("manual", date: today.adding(days: 1), amount: -100, postsTransaction: false),
        ]

        let entries = ScheduleRegisterProjection.upcomingEntries(
            schedules: schedules,
            statuses: ["manual": .upcoming],
            activeAccountIds: ["account-1"],
            today: today
        )

        #expect(entries.map(\.schedule.id) == ["manual"])
    }

    @Test func closedAndMissingAccountSchedulesAreExcluded() {
        let schedules = [
            schedule("posting", date: today.adding(days: 1), amount: -100),
            schedule("closed", date: today.adding(days: 2), accountId: "closed", amount: -200),
            schedule("deleted-account", date: today.adding(days: 2), accountId: "deleted", amount: -200),
            schedule("missing-account", date: today.adding(days: 3), accountId: nil, amount: -300),
        ]
        let statuses: [String: ScheduleStatus] = [
            "posting": .upcoming,
            "closed": .upcoming,
            "deleted-account": .upcoming,
            "missing-account": .upcoming,
        ]

        let entries = ScheduleRegisterProjection.upcomingEntries(
            schedules: schedules,
            statuses: statuses,
            activeAccountIds: ["account-1"],
            today: today
        )

        #expect(entries.map(\.schedule.id) == ["posting"])
    }

    @Test func paidAndScheduledStatusesAreExcluded() {
        let schedules = [
            schedule("paid", date: today.adding(days: 1), amount: -100),
            schedule("scheduled", date: today.adding(days: 2), amount: -200),
            schedule("due", date: today, amount: -300),
        ]
        let statuses: [String: ScheduleStatus] = [
            "paid": .paid,
            "scheduled": .scheduled,
            "due": .due,
        ]

        let entries = ScheduleRegisterProjection.upcomingEntries(
            schedules: schedules,
            statuses: statuses,
            activeAccountIds: ["account-1"],
            today: today
        )

        #expect(entries.map(\.schedule.id) == ["due"])
    }

    @Test func allAccountsEntriesHaveNoProjectedBalance() {
        let schedules = [
            schedule("account-2", date: today.adding(days: 1), accountId: "account-2", amount: -100),
            schedule("account-1", date: today.adding(days: 2), amount: 100),
        ]

        let entries = ScheduleRegisterProjection.upcomingEntries(
            schedules: schedules,
            statuses: ["account-2": .upcoming, "account-1": .upcoming],
            activeAccountIds: ["account-1", "account-2"],
            today: today
        )

        #expect(entries.map(\.schedule.id) == ["account-1", "account-2"])
        #expect(entries.allSatisfy { $0.runningBalance == nil })
    }

    @Test func recurringSchedulesRepeatAcrossTheUpcomingWindow() {
        let daily = schedule("daily", date: today, amount: -100, repeats: RecurConfig(frequency: .daily, start: today))

        let entries = ScheduleRegisterProjection.upcomingEntries(
            schedules: [daily],
            statuses: ["daily": .due],
            accountId: "account-1",
            activeAccountIds: ["account-1"],
            startingBalance: 1000,
            upcomingLength: "3",
            today: today
        )

        #expect(entries.map(\.date) == (0...3).reversed().map { today.adding(days: $0) })
        #expect(Set(entries.map(\.id)).count == 4)
        #expect(entries.compactMap(\.runningBalance) == [600, 700, 800, 900])
        // Only the schedule's own next date carries its status; later ones are upcoming, as upstream's forceUpcoming.
        #expect(entries.map { $0.status(in: ["daily": .due], today: today) } == [.upcoming, .upcoming, .upcoming, .due])
    }

    @Test func longMissedRepeatsStartOneUpcomingWindowBack() {
        let yearAgo = today.adding(days: -365)
        let daily = schedule("daily", date: yearAgo, amount: -100, repeats: RecurConfig(frequency: .daily, start: yearAgo))

        let entries = ScheduleRegisterProjection.upcomingEntries(
            schedules: [daily],
            statuses: ["daily": .missed],
            activeAccountIds: ["account-1"],
            upcomingLength: "7",
            today: today
        )

        // The next date stays, since every row's actions target it; older repeats are dropped.
        #expect(entries.map(\.date) == (-7...7).reversed().map { today.adding(days: $0) } + [yearAgo])
    }

    @Test func customUpcomingLengthOverridesTheBudgetWindowForRepeats() {
        let wednesday = today.adding(days: 1)
        let weekly = schedule(
            "weekly", date: wednesday, amount: 500,
            repeats: RecurConfig(frequency: .weekly, start: wednesday), customUpcomingLength: "oneMonth"
        )

        let entries = ScheduleRegisterProjection.upcomingEntries(
            schedules: [weekly],
            statuses: ["weekly": .upcoming],
            activeAccountIds: ["account-1"],
            upcomingLength: "7",
            today: today
        )

        #expect(entries.map(\.date) == [28, 21, 14, 7, 0].map { wednesday.adding(days: $0) })
    }

    @Test func weekendSolvedRepeatsListEachOccurrenceOnce() {
        let saturday = DayDate(year: 2026, month: 10, day: 10)
        let weekly = schedule(
            "weekly", date: DayDate(year: 2026, month: 10, day: 9), amount: -100,
            repeats: RecurConfig(frequency: .weekly, start: saturday, skipWeekend: true, weekendSolveMode: "before")
        )

        let entries = ScheduleRegisterProjection.upcomingEntries(
            schedules: [weekly],
            statuses: ["weekly": .upcoming],
            activeAccountIds: ["account-1"],
            upcomingLength: "21",
            today: today
        )

        // Each Saturday solves back to the Friday already listed; the loop steps past it.
        #expect(entries.map(\.date) == [23, 16, 9].map { DayDate(year: 2026, month: 10, day: $0) })
    }

    // MARK: - Transfers (GH #904)

    /// A card payment booked on the card, paid from checking.
    private func cardPayment(date: DayDate, amount: Int = 300, repeats: RecurConfig? = nil) -> ScheduleSummary {
        schedule("card-payment", date: date, accountId: "card", payeeId: "to-checking", amount: amount, repeats: repeats)
    }

    @Test func transfersShowInvertedInTheOtherAccount() {
        let schedules = [
            cardPayment(date: today.adding(days: 2)),
            schedule("rent", date: today.adding(days: 1), accountId: "checking", amount: -100),
            schedule("card-to-savings", date: today.adding(days: 1), accountId: "card", payeeId: "to-savings", amount: 50),
        ]
        let statuses: [String: ScheduleStatus] = ["card-payment": .upcoming, "rent": .upcoming, "card-to-savings": .upcoming]

        let checking = ScheduleRegisterProjection.upcomingEntries(
            schedules: schedules,
            statuses: statuses,
            accountId: "checking",
            activeAccountIds: ["checking", "card", "savings"],
            transferPayeeIds: ["to-checking"],
            startingBalance: 1000,
            today: today
        )

        #expect(checking.map(\.schedule.id) == ["card-payment", "rent"])
        #expect(checking.map(\.invertedInto) == ["checking", nil])
        // The payment leaves checking, so its balance goes down.
        #expect(checking.map(\.runningBalance) == [600, 900])

        let card = ScheduleRegisterProjection.upcomingEntries(
            schedules: schedules,
            statuses: statuses,
            accountId: "card",
            activeAccountIds: ["checking", "card", "savings"],
            startingBalance: -500,
            today: today
        )

        #expect(card.map(\.schedule.id) == ["card-payment", "card-to-savings"])
        #expect(card.allSatisfy { $0.invertedInto == nil })
        #expect(card.map(\.runningBalance) == [-150, -450])
    }

    @Test func invertedRepeatsCarryTheBalanceDownAndMissedOnesStayOutOfIt() {
        let start = today.adding(days: -2)
        let daily = cardPayment(date: start, repeats: RecurConfig(frequency: .daily, start: start))

        let entries = ScheduleRegisterProjection.upcomingEntries(
            schedules: [daily],
            statuses: ["card-payment": .missed],
            accountId: "checking",
            activeAccountIds: ["checking", "card"],
            transferPayeeIds: ["to-checking"],
            startingBalance: 1000,
            upcomingLength: "2",
            today: today
        )

        #expect(entries.map(\.date) == (-2...2).reversed().map { today.adding(days: $0) })
        #expect(entries.allSatisfy { $0.invertedInto == "checking" })
        #expect(entries.map(\.runningBalance) == [100, 400, 700, nil, nil])
    }

    @Test func allAccountsListsATransferOnceUninverted() {
        let entries = ScheduleRegisterProjection.upcomingEntries(
            schedules: [cardPayment(date: today.adding(days: 2))],
            statuses: ["card-payment": .upcoming],
            activeAccountIds: ["checking", "card"],
            transferPayeeIds: ["to-checking"],
            today: today
        )

        #expect(entries.map(\.schedule.id) == ["card-payment"])
        #expect(entries.map(\.invertedInto) == [nil])
    }

    @Test func invertedRangeNegatesTheRoundedAmount() {
        var payment = cardPayment(date: today.adding(days: 2))
        // Posts 4: half a cent rounds up. Negating the range first would post -3.
        payment.amount = .range(3, 4)

        let entries = ScheduleRegisterProjection.upcomingEntries(
            schedules: [payment],
            statuses: ["card-payment": .upcoming],
            accountId: "checking",
            activeAccountIds: ["checking", "card"],
            transferPayeeIds: ["to-checking"],
            startingBalance: 1000,
            today: today
        )

        #expect(entries.map(\.runningBalance) == [996])
    }

    /// As upstream, only the schedule's own account being closed hides it.
    @Test(arguments: [(Set(["checking"]), false), (Set(["card"]), true)])
    func onlyTheSchedulesOwnClosedAccountHidesATransfer(activeAccountIds: Set<String>, shown: Bool) {
        let entries = ScheduleRegisterProjection.upcomingEntries(
            schedules: [cardPayment(date: today.adding(days: 2))],
            statuses: ["card-payment": .upcoming],
            accountId: "checking",
            activeAccountIds: activeAccountIds,
            transferPayeeIds: ["to-checking"],
            today: today
        )

        #expect(entries.map(\.invertedInto) == (shown ? ["checking"] : []))
    }

    @Test func invertedEntryNamesThisAccountWithTheScheduleAccountAsPayee() {
        let accounts = ["checking": "Checking", "card": "Card"]
        let payees = ["to-checking": "Transfer payee"]
        let payment = cardPayment(date: today)

        let own = UpcomingScheduleEntry(schedule: payment, date: today, runningBalance: nil)
            .names(account: { accounts[$0] }, payee: { payees[$0] })
        let inverted = UpcomingScheduleEntry(schedule: payment, date: today, runningBalance: nil, invertedInto: "checking")
            .names(account: { accounts[$0] }, payee: { payees[$0] })

        #expect(own.account == "Card")
        #expect(own.payee == "Transfer payee")
        #expect(inverted.account == "Checking")
        #expect(inverted.payee == "Card")
    }

    /// The window opens on Saturday 31 January, whose occurrence is the next
    /// date itself once moved back to Friday the 30th.
    @Test func weekendMovedNextDateDoesNotHideTheLaterOccurrences() {
        let next = DayDate(year: 2026, month: 1, day: 30)
        let weekly = schedule("weekly", date: next, amount: -100, repeats: RecurConfig(
            frequency: .weekly, start: DayDate(year: 2026, month: 1, day: 3),
            skipWeekend: true, weekendSolveMode: "before"
        ))

        let entries = ScheduleRegisterProjection.upcomingEntries(
            schedules: [weekly],
            statuses: ["weekly": .missed],
            accountId: "account-1",
            activeAccountIds: ["account-1"],
            startingBalance: 1000,
            upcomingLength: "7",
            today: DayDate(year: 2026, month: 2, day: 7)
        )

        #expect(entries.map(\.date.iso).sorted() == ["2026-01-30", "2026-02-06", "2026-02-13"])
    }
}
