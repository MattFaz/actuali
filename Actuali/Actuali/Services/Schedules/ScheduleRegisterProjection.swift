import Foundation

struct UpcomingScheduleEntry: Identifiable {
    let schedule: ScheduleSummary
    let date: DayDate
    let runningBalance: Int?
    /// Set when the row is a transfer booked on another account, shown
    /// inverted in this account's register (upstream `inverseBasedOnAccount`).
    var invertedInto: String?

    /// The account and payee names the row shows. An inverted transfer names
    /// this register's account, with the schedule's account as the payee
    /// (upstream swaps in that account's transfer payee).
    func names(account: (String) -> String?, payee: (String) -> String?) -> (account: String?, payee: String?) {
        guard let invertedInto else {
            return (schedule.accountId.flatMap(account), schedule.payeeId.flatMap(payee))
        }
        return (account(invertedInto), schedule.accountId.flatMap(account))
    }

    /// A recurring schedule shows once per occurrence, so the date keeps rows
    /// apart (upstream's `preview/<schedule>/<date>`).
    var id: String {
        "\(schedule.id)/\(date.iso)"
    }

    /// Only the schedule's own next date and the missed repeats before today
    /// carry its status; later occurrences are upcoming (upstream `forceUpcoming`).
    func status(in statuses: [String: ScheduleStatus], today: DayDate = .today()) -> ScheduleStatus {
        date == schedule.nextDate || date < today ? statuses[schedule.id] ?? .scheduled : .upcoming
    }
}

enum ScheduleRegisterProjection {
    /// `transferPayeeIds` are the payees that transfer into `accountId`.
    static func upcomingEntries(
        schedules: [ScheduleSummary],
        statuses: [String: ScheduleStatus],
        accountId: String? = nil,
        activeAccountIds: Set<String>,
        transferPayeeIds: Set<String> = [],
        startingBalance: Int? = nil,
        upcomingLength: String? = nil,
        today: DayDate = .today()
    ) -> [UpcomingScheduleEntry] {
        let upcoming = schedules.flatMap { schedule -> [(schedule: ScheduleSummary, date: DayDate, invertedInto: String?)] in
            guard let date = schedule.nextDate,
                  let scheduleAccountId = schedule.accountId,
                  !schedule.completed,
                  activeAccountIds.contains(scheduleAccountId),
                  [.upcoming, .due, .missed].contains(statuses[schedule.id])
            else { return [] }

            // A transfer booked on the other account belongs here too, inverted
            // (upstream `isScheduleRelevantToAccount`).
            // ponytail: split schedules stay whole. Upstream inverts only the split
            // lines whose payee transfers here, so a split line with its own
            // transfer payee is missed, and a split whose parent payee transfers
            // here is inverted in full. Fixing it needs the register to expand
            // split schedules first, which it doesn't yet.
            let invertedInto: String?
            if accountId == nil || scheduleAccountId == accountId {
                invertedInto = nil
            } else if let payeeId = schedule.payeeId, transferPayeeIds.contains(payeeId) {
                invertedInto = accountId
            } else {
                return []
            }

            return occurrences(of: schedule, from: date, upcomingLength: upcomingLength, today: today)
                .map { (schedule, $0, invertedInto) }
        }.sorted { first, second in
            if first.date != second.date {
                return first.date < second.date
            }
            return (first.schedule.sortOrder ?? 0) < (second.schedule.sortOrder ?? 0)
        }

        // Accumulate forward, then display newest first like the transaction register.
        // Missed rows are display-only, so they neither carry nor move the balance.
        var balance = startingBalance
        return upcoming.map { item in
            if item.date < today {
                return UpcomingScheduleEntry(
                    schedule: item.schedule, date: item.date, runningBalance: nil, invertedInto: item.invertedInto
                )
            }
            if let current = balance {
                // Negate the rounded amount, not the range: upstream inverts the
                // preview's amount after `getScheduledAmount` has rounded it.
                let amount = item.schedule.postAmount
                balance = current + (item.invertedInto == nil ? amount : -amount)
            }
            return UpcomingScheduleEntry(
                schedule: item.schedule,
                date: item.date,
                runningBalance: balance,
                invertedInto: item.invertedInto
            )
        }.reversed()
    }

    /// Every occurrence from `nextDate` to the end of the schedule's upcoming
    /// window, as upstream `computeSchedulePreviewTransactions`.
    private static func occurrences(
        of schedule: ScheduleSummary,
        from nextDate: DayDate,
        upcomingLength: String?,
        today: DayDate
    ) -> [DayDate] {
        guard case .recurring(let config) = schedule.dateCondition else { return [nextDate] }
        let days = ScheduleUpcomingLength.days(for: schedule.customUpcomingLength ?? upcomingLength, today: today)
        let end = today.adding(days: days)
        // ponytail: missed repeats start one upcoming window back, so a schedule
        // neglected for months cannot fill the register (upstream lists them all).
        // The next date always stays because every row's actions target it.
        let floor = today.adding(days: -days)
        guard nextDate < floor else { return ScheduleRecurrence.occurrences(of: config, from: nextDate, through: end) }
        guard var start = ScheduleRecurrence.nextOccurrence(config: config, onOrAfter: floor)
        else { return [nextDate] }
        // A weekend `floor` can find the next date again, moved back to Friday.
        if start <= nextDate {
            start = ScheduleRecurrence.nextDate(config: config, after: nextDate) ?? start
        }
        guard start > nextDate, start <= end else { return [nextDate] }
        return [nextDate] + ScheduleRecurrence.occurrences(of: config, from: start, through: end)
    }
}
