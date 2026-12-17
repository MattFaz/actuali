/// One possible subscription per account and mapped payee. Charges are newest first.
struct SubscriptionCandidate: Identifiable {
    struct Key: Hashable {
        let account: String
        let payee: String
    }

    enum Cadence: Int, CaseIterable {
        case weekly = 52, monthly = 12, quarterly = 4, yearly = 1

        func next(after date: DayDate) -> DayDate {
            self == .weekly ? date.adding(days: 7) : date.adding(months: 12 / rawValue)
        }

        /// A February charge on the 28th can mean either the 28th or month end.
        func latestNext(after date: DayDate) -> DayDate {
            let due = next(after: date)
            guard self != .weekly, date.day == DayDate.lastDay(year: date.year, month: date.month) else { return due }
            return DayDate(year: due.year, month: due.month, day: DayDate.lastDay(year: due.year, month: due.month))
        }

        func matches(_ date: DayDate, after previous: DayDate) -> Bool {
            next(after: previous).days(until: date) >= -2 && latestNext(after: previous).days(until: date) <= 2
        }

        func monthlyCost(_ charge: Transaction) -> Int {
            (-charge.amount * rawValue + 6) / 12
        }

        func matches(_ config: RecurConfig) -> Bool {
            switch config.frequency {
            case .weekly: self == .weekly && config.interval == 1
            case .monthly: self != .weekly && config.interval == 12 / rawValue
            case .yearly: self == .yearly && config.interval == 1
            case .daily: self == .weekly && config.interval == 7
            }
        }
    }

    let key: Key
    let charges: [Transaction]
    let cadence: Cadence
    let isScheduled: Bool
    var latest: Transaction {
        charges[0]
    }

    var previous: Transaction {
        charges[1]
    }

    var id: String {
        latest.id
    }

    var monthlyCost: Int {
        cadence.monthlyCost(latest)
    }

    /// A schedule for this charge: its payee, account and cadence, from the latest charge's date and amount.
    var scheduleFields: ScheduleFormFields {
        let start = DayDate(yyyymmdd: latest.date)!
        // A plain monthly rule skips months without the start day, so past the 28th the charge recurs on
        // the last day instead, as ScheduleDiscovery's month-end sweep does. Yearly, only 29 February is
        // missing from some years; any other day keeps its exact yearly rule.
        let config = switch cadence {
        case .weekly: RecurConfig(frequency: .weekly, start: start)
        case .yearly where !(start.month == 2 && start.day == 29): RecurConfig(frequency: .yearly, start: start)
        case _ where start.day > 28:
            RecurConfig(frequency: .monthly, interval: 12 / cadence.rawValue, start: start, patterns: [.init(type: "day", value: -1)])
        case .monthly, .quarterly: RecurConfig(frequency: .monthly, interval: 12 / cadence.rawValue, start: start)
        case .yearly: RecurConfig(frequency: .yearly, start: start)
        }
        return ScheduleFormFields(payeeId: key.payee, accountId: key.account, amount: .fixed(latest.amount),
                                  amountOp: .isApprox, date: .recurring(config))
    }

    var monthlyChange: Int {
        monthlyCost - cadence.monthlyCost(previous)
    }

    init?(key: Key, charges: [Transaction], schedules: [ScheduleSummary], today: DayDate) {
        // ponytail: mixed purchases at one merchant can hide a series. Prefer
        // missing it to inferring a price rise from unrelated purchases.
        guard charges.count == 3,
              charges.allSatisfy({ (-9_007_199_254_740_992..<0).contains($0.amount) }),
              charges[1].amount == charges[2].amount || charges[0].amount == charges[1].amount,
              let first = DayDate(yyyymmdd: charges[2].date),
              let middle = DayDate(yyyymmdd: charges[1].date),
              let last = DayDate(yyyymmdd: charges[0].date),
              let cadence = Cadence.allCases.first(where: {
                  $0.matches(middle, after: first) &&
                      $0.matches(last, after: middle)
              }),
              today <= cadence.latestNext(after: last).adding(days: 2)
        else { return nil }

        self.key = key
        self.charges = charges
        self.cadence = cadence
        isScheduled = charges.contains { $0.schedule != nil } || schedules.contains {
            guard !$0.completed, $0.accountId == key.account, $0.payeeId == key.payee,
                  case .recurring(let config) = $0.dateCondition else { return false }
            return cadence.matches(config)
        }
    }
}
