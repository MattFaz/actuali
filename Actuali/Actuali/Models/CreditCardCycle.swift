import Foundation

/// Billing cycle and statement date logic for credit card accounts.
/// Stored per-budget in UserDefaults (lazy / lightweight: `[accountId: statementDay]`
/// plus `[accountId: dueOffsetDays]`).
struct CreditCardCycle: Equatable, Hashable {
    /// How the payment due date is calculated: either relative to statement closing,
    /// or a fixed calendar day of the month.
    enum PaymentDue: Equatable, Hashable, Sendable {
        case daysAfter(Int)
        case dayOfMonth(Int)
    }

    /// Day of the month the statement closes (1...31).
    let statementDay: Int

    /// Payment due rule for this card.
    let paymentDue: PaymentDue

    /// Days between statement closing and payment due date when using relative offset,
    /// or `defaultDueOffsetDays` when using a fixed day of the month.
    var dueOffsetDays: Int {
        switch paymentDue {
        case .daysAfter(let days): days
        case .dayOfMonth: Self.defaultDueOffsetDays
        }
    }

    /// Applied to cards configured before the offset became per-card.
    static let defaultDueOffsetDays = 15

    /// Widest offset the picker offers; also bounds the pending-statement walk
    /// in `upcomingDueDate`.
    static let maxDueOffsetDays = 60

    /// Days before an annual-fee renewal / card anniversary that the card surfaces a reminder.
    static let renewalNoticeDays = 30

    struct FeeRenewal: Equatable, Hashable, Sendable {
        let date: DayDate
        let daysUntil: Int
        /// `nil` = not set, `0` = No Annual Fee (LTF), `> 0` = annual fee in cents.
        let fee: Int?
    }

    /// Next yearly renewal date on or after `today`, advancing `anchor` in 12-month steps.
    nonisolated static func nextFeeRenewal(anchor: DayDate, today: DayDate = .today()) -> DayDate {
        var years = 0
        var next = anchor
        while next < today {
            years += 1
            next = anchor.adding(months: 12 * years)
        }
        return next
    }

    /// Returns the upcoming renewal when within `renewalNoticeDays` (30 days) of `today`.
    nonisolated static func upcomingFeeRenewal(
        fee: Int?,
        renewalDate: Int?,
        today: DayDate = .today()
    ) -> FeeRenewal? {
        guard let renewalDate, let anchor = DayDate(yyyymmdd: renewalDate) else { return nil }
        let next = nextFeeRenewal(anchor: anchor, today: today)
        let daysUntil = today.days(until: next)
        guard (0...renewalNoticeDays).contains(daysUntil) else { return nil }
        return FeeRenewal(date: next, daysUntil: daysUntil, fee: fee)
    }

    init(statementDay: Int, paymentDue: PaymentDue = .daysAfter(Self.defaultDueOffsetDays)) {
        self.statementDay = statementDay
        self.paymentDue = paymentDue
    }

    /// Clamps statement day to the given month's actual length.
    private func clampedDay(year: Int, month: Int) -> Int {
        min(statementDay, DayDate.lastDay(year: year, month: month))
    }

    /// The active billing cycle date range containing `today`.
    /// E.g., if statementDay = 15 and today is Feb 20, 2026:
    /// Start: Feb 16, 2026 (day after Feb 15 statement)
    /// End: Mar 15, 2026 (next statement closing date)
    /// E.g., if statementDay = 15 and today is Feb 10, 2026:
    /// Start: Jan 16, 2026
    /// End: Feb 15, 2026
    func cycleRange(for today: DayDate = .today()) -> (start: DayDate, end: DayDate) {
        let currentMonthCloseDay = clampedDay(year: today.year, month: today.month)
        if today.day > currentMonthCloseDay {
            // Cycle closes next month
            let start = DayDate(year: today.year, month: today.month, day: currentMonthCloseDay).adding(days: 1)
            let nextMonth = today.adding(months: 1)
            let endDay = clampedDay(year: nextMonth.year, month: nextMonth.month)
            let end = DayDate(year: nextMonth.year, month: nextMonth.month, day: endDay)
            return (start, end)
        } else {
            // Cycle closes this month
            let prevMonth = today.adding(months: -1)
            let prevCloseDay = clampedDay(year: prevMonth.year, month: prevMonth.month)
            let start = DayDate(year: prevMonth.year, month: prevMonth.month, day: prevCloseDay).adding(days: 1)
            let end = DayDate(year: today.year, month: today.month, day: currentMonthCloseDay)
            return (start, end)
        }
    }

    /// The statement that closed before the active cycle started.
    func previousStatementDate(for today: DayDate = .today()) -> DayDate {
        cycleRange(for: today).start.adding(days: -1)
    }

    /// Calculates the payment due date corresponding to a given statement closing date.
    func dueDate(forStatement statement: DayDate) -> DayDate {
        switch paymentDue {
        case .daysAfter(let days):
            return statement.adding(days: days)
        case .dayOfMonth(let day):
            // If dueDay > statementDay: payment is due in the same month as statement closing (e.g. 5th -> 25th).
            // If dueDay <= statementDay: payment is due in the following month (e.g. 15th -> 1st).
            let month = (day > statementDay) ? statement : statement.adding(months: 1)
            let clamped = min(day, DayDate.lastDay(year: month.year, month: month.month))
            return DayDate(year: month.year, month: month.month, day: clamped)
        }
    }

    /// The statement closing date whose payment is next due.
    /// Walks back through closed statements rather than assuming only the most
    /// recent one is pending, in case offset exceeds a monthly cycle.
    func upcomingStatementDate(for today: DayDate = .today()) -> DayDate {
        var pendingStatement = cycleRange(for: today).end
        var statement = previousStatementDate(for: today)
        for _ in 0...(dueOffsetDays / 28 + 1) {
            let statementDue = dueDate(forStatement: statement)
            guard today <= statementDue else { break }
            pendingStatement = statement
            statement = previousStatementDate(for: statement)
        }
        return pendingStatement
    }

    /// Payment due date of the statement still open on `today`. The statement
    /// dues end with this entry once every closed statement is past due.
    func openCycleDueDate(for today: DayDate = .today()) -> DayDate {
        dueDate(forStatement: cycleRange(for: today).end)
    }

    /// Next upcoming payment due date.
    func upcomingDueDate(for today: DayDate = .today()) -> DayDate {
        dueDate(forStatement: upcomingStatementDate(for: today))
    }

    /// The last three closed billing statement cycles, ordered newest to oldest.
    /// Each item contains the statement's cycle start, cycle end (closing date), and payment due date.
    func recentStatementCycles(today: DayDate = .today()) -> [(start: DayDate, end: DayDate, dueDate: DayDate)] {
        var cycles: [(start: DayDate, end: DayDate, dueDate: DayDate)] = []
        var currentEnd = previousStatementDate(for: today)
        for _ in 0..<3 {
            let prevEnd = previousStatementDate(for: currentEnd)
            let start = prevEnd.adding(days: 1)
            let due = dueDate(forStatement: currentEnd)
            cycles.append((start: start, end: currentEnd, dueDate: due))
            currentEnd = prevEnd
        }
        return cycles
    }

    /// Status of the payment due for a credit card statement.
    struct StatementDue: Equatable, Hashable, Sendable {
        /// Balance in cents owed when the statement closed (positive).
        let statementBalance: Int
        /// Cleared payments/credits in cents received since the statement closed (positive).
        let paymentsSince: Int
        /// Uncleared (`cleared = 0`) payments/credits in cents received since the statement closed (positive).
        let pendingPaymentsSince: Int
        /// Remaining balance in cents to pay for this statement (positive).
        let remainingDue: Int
        /// Payment due date for this statement.
        let dueDate: DayDate

        /// Whether this statement has been fully paid off.
        var isPaid: Bool {
            remainingDue == 0 && statementBalance > 0
        }

        /// Whether uncleared payments cover the remaining statement balance.
        var isPending: Bool {
            remainingDue > 0 && pendingPaymentsSince >= remainingDue
        }
    }

    /// Record of a closed credit card billing statement with spend, due, and transaction metrics.
    struct StatementRecord: Identifiable, Equatable, Hashable, Sendable {
        var id: Int {
            endDate.yyyymmdd
        }

        let startDate: DayDate
        let endDate: DayDate
        let dueDate: DayDate
        /// Balance in cents owed when the statement closed (positive).
        let statementBalance: Int
        /// Cleared payments/credits in cents received since the statement closed (positive).
        let paymentsSince: Int
        /// Uncleared (`cleared = 0`) payments/credits in cents received since the statement closed (positive).
        let pendingPaymentsSince: Int
        /// Remaining balance in cents to pay for this statement (positive).
        let remainingDue: Int
        /// Outflow spend in cents during the billing cycle (positive).
        let totalSpend: Int

        /// Whether this statement has been fully paid off.
        var isPaid: Bool {
            remainingDue == 0 && statementBalance > 0
        }

        /// Whether uncleared payments cover the remaining statement balance.
        var isPending: Bool {
            remainingDue > 0 && pendingPaymentsSince >= remainingDue
        }
    }

    /// The statement still awaiting payment: the first unpaid one that isn't
    /// past due, else the first not-yet-due one even if already paid. Shared
    /// by AccountDetailView and the cards row so both screens pick the same
    /// statement (GH #535).
    static func pendingStatementDue(
        in dues: [StatementDue],
        today: DayDate = .today()
    ) -> StatementDue? {
        dues.first { today <= $0.dueDate && $0.remainingDue > 0 }
            ?? dues.first { today <= $0.dueDate }
    }

    /// Computes the statement payment status given raw balances and payments.
    /// `liveBalance` in Actual already includes uncleared transactions, so hold
    /// `pendingPaymentsSince` back only until `dueDate` passes. After that they
    /// count as payments, so manually entered payments that are never marked
    /// cleared still settle the statement.
    static func calculateStatementDue(
        statementRawBalance: Int,
        paymentsSince: Int,
        pendingPaymentsSince: Int = 0,
        liveBalance: Int,
        dueDate: DayDate,
        today: DayDate = .today()
    ) -> StatementDue {
        let statementOwed = max(0, -statementRawBalance)
        let held = today <= dueDate ? pendingPaymentsSince : 0
        let paid = paymentsSince + pendingPaymentsSince - held
        let unpaid = max(0, statementOwed - paid)
        let remaining = min(unpaid, max(0, -liveBalance + held))
        return StatementDue(
            statementBalance: statementOwed,
            paymentsSince: paid,
            pendingPaymentsSince: held,
            remainingDue: remaining,
            dueDate: dueDate
        )
    }

    private static let statementMonthRegex = try! NSRegularExpression(
        pattern: #"^#stmt-(\d{4})-(0[1-9]|1[0-2])$"#,
        options: .caseInsensitive
    )

    /// Extracts a single unambiguous `#stmt-YYYY-MM` statement tag from transaction notes
    /// via `TagFilter.extractHashtags`, as `YYYYMM`. Returns `nil` when absent or conflicting.
    nonisolated static func statementTag(in notes: String?) -> Int? {
        guard let notes, notes.contains("#") else { return nil }
        let months = Set(TagFilter.extractHashtags(from: notes).compactMap { tag -> Int? in
            let range = NSRange(tag.startIndex..., in: tag)
            guard let match = statementMonthRegex.firstMatch(in: tag, range: range),
                  let yearRange = Range(match.range(at: 1), in: tag),
                  let monthRange = Range(match.range(at: 2), in: tag),
                  let year = Int(tag[yearRange]),
                  let month = Int(tag[monthRange]) else {
                return nil
            }
            return year * 100 + month
        })
        return months.count == 1 ? months.first : nil
    }

    /// `YYYYMMDD` key that places a transaction on or before a statement closing date.
    /// A `#stmt-YYYY-MM` tag maps to day 00 of that month, so it sorts before every
    /// closing date in the month (`20261100 <= 20261115`). Transfers ignore statement
    /// tags so payments stay anchored to their date.
    nonisolated static func effectiveStatementDate(date: Int, notes: String?, isTransfer: Bool) -> Int {
        if !isTransfer, let tag = statementTag(in: notes) {
            return tag * 100
        }
        return date
    }

    /// Whether a transaction belongs to the `[start, end]` billing cycle,
    /// honouring a single non-transfer `#stmt-YYYY-MM` note tag over its date.
    nonisolated static func isTransactionInCycle(
        date: Int,
        notes: String?,
        isTransfer: Bool,
        start: DayDate,
        end: DayDate
    ) -> Bool {
        if !isTransfer, let tag = statementTag(in: notes) {
            return tag == end.year * 100 + end.month
        }
        return date >= start.yyyymmdd && date <= end.yyyymmdd
    }

    /// Days remaining until the current billing cycle closes.
    func daysRemainingInCycle(for today: DayDate = .today()) -> Int {
        let (_, end) = cycleRange(for: today)
        return max(0, today.days(until: end))
    }

    /// Days remaining until the next payment due date.
    func daysUntilDue(for today: DayDate = .today(), dueDate: DayDate? = nil) -> Int {
        let due = dueDate ?? upcomingDueDate(for: today)
        return max(0, today.days(until: due))
    }

    /// One-line payment summary ("Due 30 Aug 2026 (9d)"). Shared by the Credit
    /// Cards row and the account detail header so the two can't word the same
    /// fact differently.
    func dueSummary(for today: DayDate = .today(), dueDate: DayDate? = nil) -> String {
        let dueDate = dueDate ?? upcomingDueDate(for: today)
        let days = daysUntilDue(for: today, dueDate: dueDate)
        if days == 0 {
            return String(localized: "Due today")
        }
        if days == 1 {
            return String(localized: "Due tomorrow")
        }
        let dueStr = Transaction.formattedDate(from: dueDate.yyyymmdd, style: .abbreviated)
        return String(format: String(localized: "Due %@ (%lldd)"), dueStr, Int64(days))
    }

    /// Compact variant of `dueSummary` for pill badges ("Due in 27d"). Defers to
    /// `dueSummary` within a day of the due date, so the two can't drift on the
    /// wording that matters most.
    func dueShortSummary(for today: DayDate = .today(), dueDate: DayDate? = nil) -> String {
        let days = daysUntilDue(for: today, dueDate: dueDate)
        return days <= 1
            ? dueSummary(for: today, dueDate: dueDate)
            : String(format: String(localized: "Due in %lldd"), Int64(days))
    }

    /// Amount line for a credit card row in the bills list: "Due $342.18" while
    /// the statement is owed, the plain amount once paid — the row's status text
    /// already says "Paid" (GH #535). The label is a parameter so tests pin the
    /// spacing without locale setup.
    static func billAmountText(dueLabel: String, amount: String, isPaid: Bool) -> String {
        isPaid ? amount : "\(dueLabel) \(amount)"
    }

    /// Cards-row due pill: "$342.18 · Due in 27d". A settled statement (zero
    /// remaining due) shows the summary alone (GH #535).
    static func duePillText(amount: String, summary: String, remainingDue: Int) -> String {
        remainingDue > 0 ? "\(amount) · \(summary)" : summary
    }
}
