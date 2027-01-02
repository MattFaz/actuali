import Foundation
import Testing
@testable import Actuali

/// Pins the editor's occurrence preview. The termination rules matter most:
/// a bounded recurrence must stop rather than repeat its final date, which is
/// how `nextOccurrence` reports exhaustion.
struct ScheduleUpcomingDatesTests {
    private static let today = DayDate(yyyymmdd: 20_260_813)!

    private func config(_ json: [String: Any]) -> RecurConfig {
        var merged: [String: Any] = ["frequency": "monthly", "start": "2026-01-15"]
        merged.merge(json) { _, new in new }
        return RecurConfig(json: merged)!
    }

    @Test func listsSuccessiveMonthlyOccurrences() {
        let dates = ScheduleRecurrence.upcomingDates(
            for: config([:]), count: 4, from: Self.today
        )
        #expect(dates.map(\.yyyymmdd) == [20_260_815, 20_260_915, 20_261_015, 20_261_115])
    }

    @Test func respectsAnInterval() {
        let dates = ScheduleRecurrence.upcomingDates(
            for: config(["interval": 3]), count: 3, from: Self.today
        )
        #expect(dates.map(\.yyyymmdd) == [20_261_015, 20_270_115, 20_270_415])
    }

    @Test func stopsAtAnEndDateInsteadOfRepeating() {
        let dates = ScheduleRecurrence.upcomingDates(
            for: config(["endMode": "on_date", "endDate": "2026-10-20"]),
            count: 5, from: Self.today
        )
        #expect(dates.map(\.yyyymmdd) == [20_260_815, 20_260_915, 20_261_015])
    }

    @Test func stopsAfterTheOccurrenceCount() {
        // Ten monthly occurrences from 2026-01-15 end at 2026-10-15.
        let dates = ScheduleRecurrence.upcomingDates(
            for: config(["endMode": "after_n_occurrences", "endOccurrences": 10]),
            count: 5, from: Self.today
        )
        #expect(dates.map(\.yyyymmdd) == [20_260_815, 20_260_915, 20_261_015])
    }

    /// Once a bounded recurrence is exhausted `nextOccurrence` reports it by
    /// returning the LAST occurrence. On the first iteration there is no
    /// previous date to catch that, so an ended schedule would otherwise
    /// preview a date in the past as its next occurrence.
    @Test func anEndedRecurrenceHasNoUpcomingDates() {
        let ended = config(["endMode": "on_date", "endDate": "2026-03-20"])
        #expect(ScheduleRecurrence.upcomingDates(
            for: ended, count: 4, from: Self.today
        ).isEmpty)
    }

    @Test func aRecurrenceOutOfOccurrencesHasNoUpcomingDates() {
        // Two monthly occurrences from 2026-01-15 end at 2026-02-15.
        let ended = config(["endMode": "after_n_occurrences", "endOccurrences": 2])
        #expect(ScheduleRecurrence.upcomingDates(
            for: ended, count: 4, from: Self.today
        ).isEmpty)
    }

    /// The two-day slack that allows for weekend solving must not swallow a
    /// legitimate occurrence that lands just before today.
    @Test func weekendSolvingCanStillPullTheFirstDateBackwards() {
        // 2026-08-15 is a Saturday; solving "before" moves it to Friday the 14th.
        let solved = config(["skipWeekend": true, "weekendSolveMode": "before"])
        let dates = ScheduleRecurrence.upcomingDates(
            for: solved, count: 1, from: Self.today
        )
        #expect(dates.map(\.yyyymmdd) == [20_260_814])
    }

    /// A date moved back to Friday must not end the list. Expected dates are
    /// loot-core `get-upcoming-dates`, with each date listed once.
    @Test(arguments: [
        // 31 January and 28 February 2026 are Saturdays, 31 May a Sunday.
        ("monthly", "2026-01-31", "before", "2026-01-01", ["2026-01-30", "2026-02-27", "2026-03-31", "2026-04-30"]),
        ("monthly", "2026-01-31", "before", "2026-05-01", ["2026-05-29", "2026-06-30", "2026-07-31", "2026-08-31"]),
        ("monthly", "2026-01-31", "after", "2026-01-01", ["2026-02-02", "2026-03-02", "2026-03-31", "2026-04-30"]),
        ("weekly", "2026-01-03", "before", "2026-01-01", ["2026-01-02", "2026-01-09", "2026-01-16", "2026-01-23"]),
        ("weekly", "2026-01-04", "before", "2026-01-01", ["2026-01-02", "2026-01-09", "2026-01-16", "2026-01-23"]),
        ("daily", "2026-01-01", "before", "2026-01-01", ["2026-01-01", "2026-01-02", "2026-01-05", "2026-01-06"]),
        ("daily", "2026-01-01", "after", "2026-01-01", ["2026-01-01", "2026-01-02", "2026-01-05", "2026-01-06"]),
    ])
    func weekendMovesDoNotEndTheList(frequency: String, start: String, mode: String, from: String, expected: [String]) throws {
        let moved = config(["frequency": frequency, "start": start, "skipWeekend": true, "weekendSolveMode": mode])
        let dates = try ScheduleRecurrence.upcomingDates(for: moved, count: 4, from: #require(DayDate(iso: from)))
        #expect(dates.map(\.iso) == expected)
    }

    @Test(arguments: [
        (["endMode": "after_n_occurrences", "endOccurrences": 3] as [String: any Sendable], ["2026-01-30", "2026-02-27", "2026-03-31"]),
        (["endMode": "on_date", "endDate": "2026-02-28"], ["2026-01-30", "2026-02-27"]),
    ])
    func weekendMovedListStopsAtTheEnd(end: [String: any Sendable], expected: [String]) throws {
        var json: [String: Any] = ["start": "2026-01-31", "skipWeekend": true, "weekendSolveMode": "before"]
        json.merge(end) { _, new in new }
        let dates = try ScheduleRecurrence.upcomingDates(
            for: config(json), count: 6, from: #require(DayDate(iso: "2026-01-01"))
        )
        #expect(dates.map(\.iso) == expected)
    }

    @Test func multiplePatternsProduceMultipleDatesPerMonth() {
        let dates = ScheduleRecurrence.upcomingDates(
            for: config(["patterns": [
                ["type": "day", "value": 1],
                ["type": "day", "value": 15],
            ]]),
            count: 4, from: Self.today
        )
        #expect(dates.map(\.yyyymmdd) == [20_260_815, 20_260_901, 20_260_915, 20_261_001])
    }

    @Test func draftRoundTripsThroughRecurConfig() {
        let original = config(["patterns": [["type": "MO", "value": 2]],
                               "skipWeekend": true, "weekendSolveMode": "before"])
        let round = RecurrenceDraft(config: original).config
        #expect(round.frequency == original.frequency)
        #expect(round.patterns == original.patterns)
        #expect(round.skipWeekend)
        #expect(round.weekendSolveMode == "before")
    }

    @Test func draftClampsWeekdayOrdinals() {
        var draft = RecurrenceDraft(config: config([:]))
        draft.patterns = [RecurConfig.Pattern(type: "day", value: 20)]
        // There is no 20th Monday of a month.
        draft.setPatternType(at: 0, to: "MO")
        #expect(draft.patterns[0].value == RecurrenceDraft.maxWeekdayOrdinal)
    }

    @Test func draftDropsPatternsOnNonMonthlyFrequencies() {
        var draft = RecurrenceDraft(config: config([
            "patterns": [["type": "day", "value": 5]],
        ]))
        draft.frequency = .weekly
        #expect(draft.config.patterns.isEmpty)
    }
}
