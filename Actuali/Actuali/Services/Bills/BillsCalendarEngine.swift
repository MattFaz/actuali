import Foundation

/// Filter mode for the Bills Calendar list.
enum BillFilter: String, CaseIterable, Identifiable, Sendable {
    case all = "All"
    case upcoming = "Upcoming"
    case overdue = "Overdue"
    case paid = "Paid"

    var id: String {
        rawValue
    }

    var label: String {
        String(localized: String.LocalizationValue(rawValue))
    }
}

/// Account scope for the Bills Calendar: every account, on or off budget, or one account.
enum BillAccountFilter: Hashable, Sendable {
    case all
    case onBudget
    case offBudget
    case account(String)

    /// A deleted account leaves nothing to match, so fall back to every account.
    func resolved(in accounts: [Account]) -> BillAccountFilter {
        if case .account(let id) = self, !accounts.contains(where: { $0.id == id }) {
            return .all
        }
        return self
    }
}

/// Tab switcher between Recurring Schedules and Credit Card Bills.
enum BillsTabMode: String, CaseIterable, Identifiable, Sendable {
    case recurring = "Recurring"
    case cardBills = "Card Bills"

    var id: String {
        rawValue
    }

    var label: String {
        String(localized: String.LocalizationValue(rawValue))
    }
}

/// Month cashflow summary for the bills calendar header.
struct BillsMonthSummary: Equatable, Sendable {
    let upcomingBills: Int // cents (upcoming outflows)
    let upcomingIncome: Int // cents (upcoming deposits)
    let overdueTotal: Int // cents
    let paidTotal: Int // cents
    let clearedCount: Int
    let totalCount: Int

    /// Positive means bills exceed income (amount to cover), negative means surplus.
    var upcomingNet: Int {
        upcomingBills - upcomingIncome
    }
}

/// Pure functions for generating calendar grid cells, occurrences, and summary statistics.
enum BillsCalendarEngine: Sendable {
    /// Number of blank leading cells for the configured week start (0 = Sunday ... 6 = Saturday).
    /// In `DayDate`, 1 = Sunday, 2 = Monday ... 7 = Saturday.
    static func leadingEmptyDays(year: Int, month: Int, firstDayOfWeekIdx: Int) -> Int {
        let weekday = DayDate(year: year, month: month, day: 1).weekday - 1
        // Match the Reports calendar: invalid indices fall back to Sunday.
        let weekStart = (0...6).contains(firstDayOfWeekIdx) ? firstDayOfWeekIdx : 0
        return (weekday - weekStart + 7) % 7
    }

    /// Days in the specified month (1...28/29/30/31).
    static func daysInMonth(year: Int, month: Int) -> [DayDate] {
        let count = DayDate.lastDay(year: year, month: month)
        return (1...count).map { DayDate(year: year, month: month, day: $0) }
    }

    /// Formats relative due text, e.g. "Due in 3 days", "Due today", "Overdue by 2 days", "Paid".
    static func relativeDueText(for date: DayDate, today: DayDate = .today(), status: ScheduleStatus) -> String {
        if status == .paid || status == .completed {
            return String(localized: "Paid")
        }
        let diff = today.days(until: date)
        if diff < 0 {
            let daysAgo = abs(diff)
            return daysAgo == 1
                ? String(localized: "Overdue by 1 day")
                : String(format: String(localized: "Overdue by %lld days"), Int64(daysAgo))
        } else if diff == 0 {
            return String(localized: "Due today")
        } else if diff == 1 {
            return String(localized: "Due tomorrow")
        } else {
            return String(format: String(localized: "Due in %lld days"), Int64(diff))
        }
    }

    /// Projects recurring schedules into `BillCalendarItem`s for the specified month.
    static func itemsForSchedules(
        schedules: [ScheduleSummary],
        statuses: [String: ScheduleStatus],
        paymentDates: [String: Set<DayDate>] = [:],
        accounts: [Account],
        payees: [Payee],
        categoryGroups: [CategoryGroup],
        year: Int,
        month: Int,
        today: DayDate = .today()
    ) -> [BillCalendarItem] {
        let monthStart = DayDate(year: year, month: month, day: 1)
        let monthEnd = DayDate(year: year, month: month, day: DayDate.lastDay(year: year, month: month))

        var items: [BillCalendarItem] = []

        let accountMap = Dictionary(uniqueKeysWithValues: accounts.map { ($0.id, $0.name) })
        let payeeMap = Dictionary(uniqueKeysWithValues: payees.map { ($0.id, $0.name) })
        let categoryMap = Dictionary(uniqueKeysWithValues: categoryGroups.flatMap(\.categories).map { ($0.id, $0.name) })

        for schedule in schedules {
            let title = schedule.name
                ?? schedule.payeeId.flatMap { payeeMap[$0] }
                ?? String(localized: "Scheduled Transaction")
            let accountName = schedule.accountId.flatMap { accountMap[$0] }
            let categoryName = schedule.categoryId.flatMap { categoryMap[$0] }
            let baseStatus = statuses[schedule.id] ?? (schedule.completed ? .completed : .scheduled)

            if schedule.completed {
                // Completed schedules only show if their recorded nextDate fell in this month
                if let next = schedule.nextDate, next.year == year, next.month == month {
                    items.append(
                        BillCalendarItem(
                            id: "\(schedule.id)_\(next.yyyymmdd)",
                            date: next,
                            title: title,
                            amount: schedule.postAmount,
                            categoryName: categoryName,
                            accountName: accountName,
                            accountId: schedule.accountId,
                            status: .completed,
                            kind: .schedule(schedule),
                            relativeDueText: String(localized: "Completed")
                        )
                    )
                }
                continue
            }

            // Uncompleted schedules:
            switch schedule.dateCondition {
            case .recurring(let config):
                // If nextDate is explicitly set and falls in the month, include it
                var occurrenceDates: Set<DayDate> = []

                if let next = schedule.nextDate, next.year == year, next.month == month {
                    occurrenceDates.insert(next)
                }
                // A weekend move can bring a date in from two days before the month.
                occurrenceDates.formUnion(
                    ScheduleRecurrence.upcomingDates(for: config, count: 40, from: monthStart.adding(days: -2))
                        .filter { $0 >= monthStart && $0 <= monthEnd }
                )

                let sortedDates = occurrenceDates.sorted()
                for (index, date) in sortedDates.enumerated() {
                    let prevDate = index > 0 ? sortedDates[index - 1] : nil
                    let earlyBound = ScheduleStatusCalculator.occurrenceMatchStartDate(
                        nextDate: date,
                        dateOp: schedule.dateOp,
                        postsTransaction: schedule.postsTransaction,
                        frequency: config.frequency
                    )
                    let matchStart = prevDate.map { max($0.adding(days: 1), earlyBound) } ?? earlyBound

                    let nextDate = sortedDates.dropFirst(index + 1).first
                        ?? ScheduleRecurrence.nextDate(config: config, after: date)
                    let nextMatchStart = nextDate.map { next -> DayDate in
                        guard next <= today else { return next }
                        return max(date.adding(days: 1), ScheduleStatusCalculator.occurrenceMatchStartDate(
                            nextDate: next,
                            dateOp: schedule.dateOp,
                            postsTransaction: schedule.postsTransaction,
                            frequency: config.frequency
                        ))
                    }

                    let itemStatus: ScheduleStatus = if date == schedule.nextDate {
                        baseStatus
                    } else if paymentDates[schedule.id]?.contains(where: { paymentDate in
                        paymentDate >= matchStart && (nextMatchStart.map { paymentDate < $0 } ?? true)
                    }) == true {
                        .paid
                    } else if date < today {
                        .missed
                    } else if date == today {
                        .due
                    } else {
                        .upcoming
                    }

                    items.append(
                        BillCalendarItem(
                            id: "\(schedule.id)_\(date.yyyymmdd)",
                            date: date,
                            title: title,
                            amount: schedule.postAmount,
                            categoryName: categoryName,
                            accountName: accountName,
                            accountId: schedule.accountId,
                            status: itemStatus,
                            kind: .schedule(schedule),
                            relativeDueText: relativeDueText(for: date, today: today, status: itemStatus)
                        )
                    )
                }

            case .fixed(let day):
                if day.year == year, day.month == month {
                    items.append(
                        BillCalendarItem(
                            id: "\(schedule.id)_\(day.yyyymmdd)",
                            date: day,
                            title: title,
                            amount: schedule.postAmount,
                            categoryName: categoryName,
                            accountName: accountName,
                            accountId: schedule.accountId,
                            status: baseStatus,
                            kind: .schedule(schedule),
                            relativeDueText: relativeDueText(for: day, today: today, status: baseStatus)
                        )
                    )
                }

            case .unsupported, nil:
                if let next = schedule.nextDate, next.year == year, next.month == month {
                    items.append(
                        BillCalendarItem(
                            id: "\(schedule.id)_\(next.yyyymmdd)",
                            date: next,
                            title: title,
                            amount: schedule.postAmount,
                            categoryName: categoryName,
                            accountName: accountName,
                            accountId: schedule.accountId,
                            status: baseStatus,
                            kind: .schedule(schedule),
                            relativeDueText: relativeDueText(for: next, today: today, status: baseStatus)
                        )
                    )
                }
            }
        }

        return items.sorted { $0.date < $1.date }
    }

    /// Projects credit card statement and payment due dates (plus any upcoming
    /// annual fee renewals not already backed by a schedule) into `BillCalendarItem`s.
    static func itemsForCreditCards(
        accounts: [Account],
        cycles: [String: CreditCardCycle],
        configs: [String: CreditCardConfig] = [:],
        statementDues: [String: [CreditCardCycle.StatementDue]] = [:],
        schedules: [ScheduleSummary] = [],
        year: Int,
        month: Int,
        today: DayDate = .today()
    ) -> [BillCalendarItem] {
        var items: [BillCalendarItem] = []

        for account in accounts where !account.closed {
            guard let cycle = cycles[account.id] else { continue }
            let dueDate = cycle.upcomingDueDate(for: DayDate(year: year, month: month, day: 1))

            if dueDate.year == year, dueDate.month == month {
                let status: ScheduleStatus
                let billAmount: Int
                let dueText: String

                let statementDue = statementDues[account.id]?.first { $0.dueDate == dueDate }

                if let statementDue {
                    if statementDue.isPaid {
                        status = .paid
                        billAmount = statementDue.statementBalance
                        dueText = String(localized: "Paid")
                    } else if statementDue.remainingDue == 0 {
                        status = .paid
                        billAmount = 0
                        dueText = String(localized: "Paid / Zero Balance")
                    } else if statementDue.isPending {
                        status = .upcoming
                        billAmount = statementDue.remainingDue
                        dueText = String(localized: "Pending")
                    } else {
                        billAmount = statementDue.remainingDue
                        if dueDate < today {
                            status = .missed
                        } else if dueDate == today {
                            status = .due
                        } else {
                            status = .upcoming
                        }
                        dueText = relativeDueText(for: dueDate, today: today, status: status)
                    }
                } else {
                    let balanceOwed = max(0, -account.balance)
                    billAmount = balanceOwed
                    if balanceOwed == 0 {
                        status = .paid
                        dueText = String(localized: "Paid / Zero Balance")
                    } else if dueDate < today {
                        status = .missed
                        dueText = relativeDueText(for: dueDate, today: today, status: status)
                    } else if dueDate == today {
                        status = .due
                        dueText = relativeDueText(for: dueDate, today: today, status: status)
                    } else {
                        status = .upcoming
                        dueText = relativeDueText(for: dueDate, today: today, status: status)
                    }
                }

                items.append(
                    BillCalendarItem(
                        id: "cc_\(account.id)_\(dueDate.yyyymmdd)",
                        date: dueDate,
                        title: account.name,
                        amount: -billAmount, // Represented as negative outflow/bill
                        categoryName: String(localized: "Credit Card Payment"),
                        accountName: account.name,
                        accountId: account.id,
                        status: status,
                        kind: .creditCard,
                        relativeDueText: dueText
                    )
                )
            }

            // ponytail: no transaction lookup here, so a fee whose date has passed is
            // left to the card's payment-due item, which already carries the posted
            // amount. Upgrade path: match the posted fee transaction and mark .paid.
            if let config = configs[account.id],
               let fee = config.annualFee, fee > 0,
               let renewalInt = config.annualFeeRenewalDate,
               let anchor = DayDate(yyyymmdd: renewalInt),
               !schedules.contains(where: { $0.id == config.annualFeeScheduleId && $0.accountId == account.id && !$0.completed }) {
                let monthStart = DayDate(year: year, month: month, day: 1)
                let renewalDate = CreditCardCycle.nextFeeRenewal(anchor: anchor, today: monthStart)
                if renewalDate.year == year, renewalDate.month == month, renewalDate >= today {
                    let feeStatus: ScheduleStatus = renewalDate == today ? .due : .upcoming
                    items.append(
                        BillCalendarItem(
                            id: "cc_fee_\(account.id)_\(renewalDate.yyyymmdd)",
                            date: renewalDate,
                            title: String(format: String(localized: "%@ Annual Fee"), account.name),
                            amount: -fee,
                            categoryName: String(localized: "Annual Fee"),
                            accountName: account.name,
                            accountId: account.id,
                            status: feeStatus,
                            kind: .creditCard,
                            relativeDueText: relativeDueText(for: renewalDate, today: today, status: feeStatus)
                        )
                    )
                }
            }
        }

        return items.sorted { $0.date < $1.date }
    }

    /// Computes month cashflow totals and cleared count.
    static func summarize(items: [BillCalendarItem]) -> BillsMonthSummary {
        // Outflows and inflows are summed separately so scheduled deposits reduce the
        // net requirement without inflating the bills totals.
        var upcomingBills = 0
        var upcomingIncome = 0
        var overdue = 0
        var paid = 0
        var cleared = 0

        for item in items {
            switch item.status {
            case .paid, .completed:
                if item.amount < 0 {
                    paid += -item.amount
                }
                cleared += 1
            case .missed:
                if item.amount < 0 {
                    overdue += -item.amount
                }
            case .due, .upcoming, .scheduled:
                if item.amount < 0 {
                    upcomingBills += -item.amount
                } else if item.amount > 0 {
                    upcomingIncome += item.amount
                }
            }
        }

        return BillsMonthSummary(
            upcomingBills: upcomingBills,
            upcomingIncome: upcomingIncome,
            overdueTotal: overdue,
            paidTotal: paid,
            clearedCount: cleared,
            totalCount: items.count
        )
    }

    /// Narrows items to an account scope. An item with no known account has no budget
    /// status, so both budget scopes keep it rather than hide a schedule the user must repair.
    static func filter(
        items: [BillCalendarItem],
        account filter: BillAccountFilter,
        accounts: [Account]
    ) -> [BillCalendarItem] {
        guard filter != .all else { return items }
        let offBudget = Dictionary(uniqueKeysWithValues: accounts.map { ($0.id, $0.offBudget) })
        return items.filter { item in
            let isOffBudget = item.accountId.flatMap { offBudget[$0] }
            switch filter {
            case .all: return true
            case .onBudget: return isOffBudget != true
            case .offBudget: return isOffBudget != false
            case .account(let id): return item.accountId == id
            }
        }
    }

    /// Filters items by the selected filter pill and optional selected date.
    static func filter(
        items: [BillCalendarItem],
        filter: BillFilter,
        selectedDate: DayDate?
    ) -> [BillCalendarItem] {
        items.filter { item in
            if let selectedDate, item.date != selectedDate {
                return false
            }
            switch filter {
            case .all:
                return true
            case .upcoming:
                return item.status == .upcoming || item.status == .due || item.status == .scheduled
            case .overdue:
                return item.status == .missed
            case .paid:
                return item.status == .paid || item.status == .completed
            }
        }
    }
}
