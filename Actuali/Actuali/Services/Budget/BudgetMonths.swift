import Foundation

/// The days each budget month covers. Actual's budget months are calendar months; with "Budget Follows
/// Month Start Day" on, a month runs from its start day to the day before the next one's, so with day 25
/// December is Dec 25 – Jan 24. Only what counts in a month changes: stored amounts keep their month.
struct BudgetMonths: Hashable, Sendable {
    static let calendar = Self()

    /// The switch itself. It can be on while months are still calendar months (start day 1).
    private(set) var followsMonthStart = false
    private var rule = MonthStartRule.calendarMonth

    init() {}

    /// From the budget's synced rows (`SyncedSettings`), never this device's copy or its holidays, so
    /// every device counts the same amounts.
    init(followsMonthStart: String?, monthStart: String?) {
        guard followsMonthStart == "true" else { return }
        self.followsMonthStart = true
        rule = monthStart.flatMap(MonthStartRule.init(syncedValue:)) ?? .calendarMonth
    }

    /// Months that start where this device's reports do, holidays included. Weekend days and holidays
    /// left over on a calendar month move nothing, so they're dropped: it must equal `.calendar`.
    init(reportRule: MonthStartRule) {
        rule = reportRule.isCalendarMonth ? .calendarMonth : reportRule
    }

    var isCalendar: Bool {
        rule.isCalendarMonth
    }

    /// The YYYYMM month a YYYYMMDD day counts in. An impossible day counts in the month it names.
    func month(of date: Int) -> Int {
        guard !isCalendar, let day = DayDate(yyyymmdd: date) else { return date / 100 }
        return DayDate(utc: rule.anchor(containing: day.utcDate)).yyyymmdd / 100
    }

    /// `month(of:)` as "yyyy-MM".
    func monthKey(of date: Int) -> String {
        let month = month(of: date)
        return String(format: "%04d-%02d", month / 100, month % 100)
    }

    func currentMonth(_ now: Date = Date()) -> String {
        monthKey(of: DayDate.today(now: now).yyyymmdd)
    }

    /// A day in the calendar month that `date`'s budget month is named after, for time frames that
    /// count back from the current month. `date` itself when months are calendar months.
    func namedMonth(containing date: Date) -> Date {
        isCalendar ? date : rule.anchor(containing: date)
    }

    /// The first and last day of a "yyyy-MM" month; nil when malformed.
    func period(_ month: String) -> ClosedRange<DayDate>? {
        guard let first = DayDate(iso: BudgetMonthMath.firstDayOfMonth(month)) else { return nil }
        return start(first)...start(first.adding(months: 1)).adding(days: -1)
    }

    /// The YYYYMMDD values that count in a YYYYMM month. A calendar month takes every value naming it,
    /// as `date / 100` does.
    func dates(in month: Int) -> ClosedRange<Int> {
        guard !isCalendar, let period = period(String(format: "%04d-%02d", month / 100, month % 100)) else {
            return month * 100...month * 100 + 99
        }
        return period.lowerBound.yyyymmdd...period.upperBound.yyyymmdd
    }

    /// Where a month begins, to compare with "yyyy-MM-dd" days. A calendar month is its own name,
    /// because upstream's string comparisons rely on that.
    func boundary(_ month: String) -> String {
        isCalendar ? month : period(month)?.lowerBound.iso ?? month
    }

    /// "Nov 25 – Dec 24" for a month that isn't a calendar month, else nil.
    func datesText(_ month: String, locale: Locale = .autoupdatingCurrent) -> String? {
        guard !isCalendar, let period = period(month) else { return nil }
        return (period.lowerBound.utcDate..<period.upperBound.utcDate)
            .formatted(Date.IntervalFormatStyle(locale: locale, timeZone: .gmt).month(.abbreviated).day())
    }

    private func start(_ first: DayDate) -> DayDate {
        isCalendar ? first : DayDate(utc: rule.start(for: first.utcDate))
    }
}
