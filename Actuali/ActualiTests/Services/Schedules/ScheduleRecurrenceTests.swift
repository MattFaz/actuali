import Foundation
import Testing
@testable import Actuali

struct ScheduleRecurrenceTests {
    private struct Fixture {
        let name: String
        let config: [String: Any]
        let queryDate: String
        let expected: String?
    }

    private static func loadFixtures() throws -> [Fixture] {
        let data = Data(recurrenceFixturesJSON.utf8)
        let raw = try JSONSerialization.jsonObject(with: data)
        guard let array = raw as? [[String: Any]] else {
            throw NSError(domain: "ScheduleRecurrenceTests", code: 1)
        }
        return array.map { obj in
            Fixture(
                name: obj["name"] as? String ?? "<unnamed>",
                config: obj["config"] as? [String: Any] ?? [:],
                queryDate: obj["queryDate"] as? String ?? "",
                expected: obj["expected"] as? String
            )
        }
    }

    @Test func allFixturesMatchLootCore() throws {
        let fixtures = try Self.loadFixtures()
        #expect(fixtures.count == 45)
        for f in fixtures {
            guard let config = RecurConfig(json: f.config) else {
                Issue.record("case \(f.name): config failed to parse")
                continue
            }
            guard let target = DayDate(iso: f.queryDate) else {
                Issue.record("case \(f.name): queryDate failed to parse")
                continue
            }
            let result = ScheduleRecurrence.nextOccurrence(config: config, onOrAfter: target)
            #expect(
                result?.iso == f.expected,
                "case \(f.name): got \(result?.iso ?? "nil"), want \(f.expected ?? "nil")"
            )
        }
    }

    // MARK: - RecurConfig robustness

    @Test func configRejectsUnknownFrequency() {
        #expect(RecurConfig(json: ["frequency": "hourly", "start": "2026-01-01"]) == nil)
    }

    @Test func configRejectsMissingOrUnparseableStart() {
        #expect(RecurConfig(json: ["frequency": "daily"]) == nil)
        #expect(RecurConfig(json: ["frequency": "daily", "start": "garbage"]) == nil)
        #expect(RecurConfig(json: ["frequency": "daily", "start": "2026-13-01"]) == nil)
    }

    /// Legacy picker state could persist interval as a string; rSchedule
    /// throws on it upstream ("interval" expects a whole number), so the
    /// config must be rejected — silently treating it as 1 would post on the
    /// wrong cadence. Absent or null interval stays 1 (upstream default).
    @Test func configRejectsNonIntegerInterval() {
        #expect(RecurConfig(json: [
            "frequency": "monthly", "start": "2026-01-01", "interval": "2",
        ]) == nil)
        #expect(RecurConfig(json: [
            "frequency": "monthly", "start": "2026-01-01",
        ])?.interval == 1)
        #expect(RecurConfig(json: [
            "frequency": "monthly", "start": "2026-01-01", "interval": NSNull(),
        ])?.interval == 1)
    }

    @Test func configRejectsMalformedPatterns() {
        let badType: [String: Any] = [
            "frequency": "monthly", "start": "2026-01-01",
            "patterns": [["type": "XX", "value": 1]],
        ]
        #expect(RecurConfig(json: badType) == nil)
        let missingValue: [String: Any] = [
            "frequency": "monthly", "start": "2026-01-01",
            "patterns": [["type": "day"]],
        ]
        #expect(RecurConfig(json: missingValue) == nil)
    }

    @Test func configRejectsOutOfRangePatternValues() {
        func config(patterns: [[String: Any]]) -> RecurConfig? {
            RecurConfig(json: ["frequency": "monthly", "start": "2026-01-01", "patterns": patterns])
        }
        #expect(config(patterns: [["type": "TU", "value": 0]]) == nil) // nth=0 weekday
        #expect(config(patterns: [["type": "day", "value": 0]]) == nil)
        #expect(config(patterns: [["type": "day", "value": 32]]) == nil)
        #expect(config(patterns: [["type": "day", "value": -32]]) == nil)
        #expect(config(patterns: [["type": "MO", "value": 6]]) == nil)
        #expect(config(patterns: [["type": "MO", "value": -6]]) == nil)
    }

    @Test func configRejectsBoundedEndModeWithoutBound() {
        #expect(RecurConfig(json: [
            "frequency": "monthly", "start": "2026-01-01", "endMode": "on_date",
        ]) == nil)
        #expect(RecurConfig(json: [
            "frequency": "monthly", "start": "2026-01-01", "endMode": "on_date", "endDate": "garbage",
        ]) == nil)
        #expect(RecurConfig(json: [
            "frequency": "monthly", "start": "2026-01-01", "endMode": "after_n_occurrences",
        ]) == nil)
        #expect(RecurConfig(json: [
            "frequency": "monthly", "start": "2026-01-01", "endMode": "after_n_occurrences", "endOccurrences": 0,
        ]) == nil)
    }

    @Test func configAcceptsValidShapes() {
        let full: [String: Any] = [
            "frequency": "monthly", "start": "2026-01-01",
            "patterns": [["type": "day", "value": -1], ["type": "FR", "value": 5], ["type": "day", "value": 31]],
            "endMode": "after_n_occurrences", "endOccurrences": 3,
        ]
        #expect(RecurConfig(json: full) != nil)
        let onDate: [String: Any] = [
            "frequency": "weekly", "start": "2026-01-07", "endMode": "on_date", "endDate": "2026-06-01",
        ]
        #expect(RecurConfig(json: onDate) != nil)
    }

    /// loot-core getNextDateFrom: an occurrence the weekend rule moved onto
    /// `today` or later is still ahead, even once its own day has passed.
    @Test(arguments: [
        ("after", nil, "2026-07-18", "2026-07-20"),
        ("after", nil, "2026-07-19", "2026-07-20"), // Sunday: Saturday's is due tomorrow
        ("after", nil, "2026-07-20", "2026-07-20"),
        ("after", nil, "2026-07-21", "2026-07-27"),
        ("after", "2026-07-18", "2026-07-19", "2026-07-20"),
        ("after", "2026-07-18", "2026-07-21", "2026-07-20"), // ended: the last one
        ("before", nil, "2026-07-18", "2026-07-17"),
        ("before", nil, "2026-07-19", "2026-07-24"),
    ] as [(String, String?, String, String)])
    func nextDateKeepsWeekendOccurrencesStillAhead(
        mode: String, end: String?, today: String, expected: String
    ) throws {
        let config = try RecurConfig(
            frequency: .weekly,
            start: #require(DayDate(iso: "2026-07-04")), // a Saturday
            skipWeekend: true,
            weekendSolveMode: mode,
            endMode: end == nil ? "never" : "on_date",
            endDate: end.flatMap { DayDate(iso: $0) }
        )
        let from = try #require(DayDate(iso: today))
        #expect(ScheduleRecurrence.nextDate(config: config, from: from)?.iso == expected)
    }
}

/// A day a month lacks falls on that month's last day. Cases ported from
/// loot-core schedules.test.ts ("monthly day-of-month clamping" and "yearly
/// February 29 clamping"), then combinations it leaves out.
struct ScheduleShortMonthTests {
    struct Case: Sendable, CustomTestStringConvertible {
        var start: String
        var frequency = RecurConfig.Frequency.monthly
        var interval = 1
        var patterns: [RecurConfig.Pattern] = []
        var count: Int?
        var endDate: String?
        var from: String?
        var expected: [String]

        var testDescription: String {
            let rules = patterns.map { "\($0.type) \($0.value)" }.joined(separator: ", ")
            return "\(frequency) \(start) every \(interval) [\(rules)] count \(count ?? 0) until \(endDate ?? "-")"
        }
    }

    private static func day(_ value: Int) -> RecurConfig.Pattern {
        .init(type: "day", value: value)
    }

    private static func friday(_ nth: Int) -> RecurConfig.Pattern {
        .init(type: "FR", value: nth)
    }

    static let upstreamMonthly: [Case] = [
        Case(start: "2024-01-31", patterns: [day(31)], expected: [
            "2024-01-31", "2024-02-29", "2024-03-31", "2024-04-30", "2024-05-31", "2024-06-30", "2024-07-31",
        ]),
        Case(start: "2023-01-31", patterns: [day(31)], expected: ["2023-01-31", "2023-02-28"]),
        Case(start: "2024-01-30", patterns: [day(30)], expected: ["2024-01-30", "2024-02-29", "2024-03-30"]),
        Case(start: "2024-01-29", patterns: [day(29)], expected: ["2024-01-29", "2024-02-29", "2024-03-29"]),
        Case(start: "2023-01-29", patterns: [day(29)], expected: ["2023-01-29", "2023-02-28"]),
        Case(start: "2024-01-31", patterns: [day(31)], count: 3, expected: ["2024-01-31", "2024-02-29", "2024-03-31"]),
        Case(start: "2024-01-30", patterns: [day(30)], count: 12, expected: [
            "2024-01-30", "2024-02-29", "2024-03-30", "2024-04-30", "2024-05-30", "2024-06-30",
            "2024-07-30", "2024-08-30", "2024-09-30", "2024-10-30", "2024-11-30", "2024-12-30",
        ]),
        Case(start: "2024-01-31", patterns: [day(31)], endDate: "2024-06-15", expected: [
            "2024-01-31", "2024-02-29", "2024-03-31", "2024-04-30", "2024-05-31",
        ]),
        Case(start: "2024-01-01", patterns: [day(15), day(31)], count: 3,
             expected: ["2024-01-15", "2024-01-31", "2024-02-15"]),
        Case(start: "2024-01-01", patterns: [day(30), day(31)], endDate: "2024-06-15", expected: [
            "2024-01-30", "2024-01-31", "2024-02-29", "2024-03-30",
            "2024-03-31", "2024-04-30", "2024-05-30", "2024-05-31",
        ]),
        Case(start: "2024-01-01", patterns: [day(30), day(31)], expected: ["2024-01-30", "2024-01-31", "2024-02-29"]),
        Case(start: "2024-01-01", patterns: [day(30), day(31)], from: "2024-04-01", expected: ["2024-04-30"]),
        Case(start: "2023-01-31", patterns: [day(-1)], expected: ["2023-01-31", "2023-02-28"]),
        Case(start: "2024-01-31", patterns: [day(-1)], expected: ["2024-01-31", "2024-02-29"]),
        Case(start: "2024-01-29", patterns: [day(29), friday(1)],
             expected: ["2024-01-29", "2024-02-02", "2024-02-29", "2024-03-01"]),
        Case(start: "2025-02-15", patterns: [day(30)], expected: ["2025-02-28"]),
        Case(start: "2023-12-31", interval: 2, patterns: [day(31)], expected: ["2023-12-31", "2024-02-29", "2024-04-30"]),
        Case(start: "2026-09-30", interval: 2, patterns: [day(30)],
             expected: ["2026-09-30", "2026-11-30", "2027-01-30", "2027-03-30"]),
        Case(start: "2027-02-28", interval: 2, patterns: [day(30)], expected: ["2027-02-28", "2027-04-30", "2027-06-30"]),
        Case(start: "2026-10-31", interval: 2, patterns: [day(31)],
             expected: ["2026-10-31", "2026-12-31", "2027-02-28", "2027-04-30"]),
        Case(start: "2026-04-30", interval: 10, patterns: [day(30)],
             expected: ["2026-04-30", "2027-02-28", "2027-12-30", "2028-10-30"]),
        Case(start: "2027-04-29", interval: 10, patterns: [day(29)], expected: ["2027-04-29", "2028-02-29", "2028-12-29"]),
        Case(start: "2026-10-31", expected: ["2026-10-31", "2026-11-30", "2026-12-31", "2027-01-31"]),
        Case(start: "2024-01-30", expected: ["2024-01-30", "2024-02-29", "2024-03-30"]),
        Case(start: "2023-02-28", expected: ["2023-02-28", "2023-03-28", "2023-04-28"]),
        Case(start: "2024-01-30", count: 3, expected: ["2024-01-30", "2024-02-29", "2024-03-30"]),
        Case(start: "2024-01-31", count: 3, expected: ["2024-01-31", "2024-02-29", "2024-03-31"]),
        Case(start: "2026-09-30", interval: 5, patterns: [day(30)], count: 3,
             expected: ["2026-09-30", "2027-02-28", "2027-07-30"]),
        Case(start: "2024-01-29", patterns: [day(29)], count: 3, expected: ["2024-01-29", "2024-02-29", "2024-03-29"]),
        Case(start: "2024-01-31", patterns: [friday(1)], expected: ["2024-02-02", "2024-03-01"]),
    ]

    static let upstreamYearly: [Case] = [
        Case(start: "2028-02-29", frequency: .yearly,
             expected: ["2028-02-29", "2029-02-28", "2030-02-28", "2031-02-28"]),
        Case(start: "2028-02-29", frequency: .yearly, interval: 2, expected: ["2028-02-29", "2030-02-28", "2032-02-29"]),
        Case(start: "2028-02-29", frequency: .yearly, count: 3, expected: ["2028-02-29", "2029-02-28", "2030-02-28"]),
        Case(start: "2028-05-15", frequency: .yearly, expected: ["2028-05-15", "2029-05-15", "2030-05-15"]),
        Case(start: "2028-02-28", frequency: .yearly, expected: ["2028-02-28", "2029-02-28", "2030-02-28"]),
    ]

    static let combinations: [Case] = [
        // An occurrence count covers days and weekdays together, not each.
        Case(start: "2024-01-01", patterns: [day(15), friday(1)], count: 3,
             expected: ["2024-01-05", "2024-01-15", "2024-02-02"]),
        // Patterns that land on the same date are one occurrence.
        Case(start: "2024-01-31", patterns: [day(-1), day(31)], count: 3,
             expected: ["2024-01-31", "2024-02-29", "2024-03-31"]),
        Case(start: "2024-01-31", patterns: [day(-1), day(15)], expected: ["2024-01-31", "2024-02-15", "2024-02-29"]),
        Case(start: "2024-01-01", patterns: [friday(4), friday(-1)], count: 3,
             expected: ["2024-01-26", "2024-02-23", "2024-03-22"]),
        Case(start: "2026-02-01", patterns: [day(29), day(30), day(31)],
             expected: ["2026-02-28", "2026-03-29", "2026-03-30"]),
        Case(start: "2025-11-30", interval: 3, patterns: [day(30)], expected: ["2025-11-30", "2026-02-28", "2026-05-30"]),
        Case(start: "2024-02-29", frequency: .yearly, endDate: "2027-02-28",
             expected: ["2024-02-29", "2025-02-28", "2026-02-28", "2027-02-28"]),
    ]

    @Test(arguments: upstreamMonthly + upstreamYearly + combinations)
    func occurrences(_ c: Case) throws {
        let start = try #require(DayDate(iso: c.start))
        let end = c.endDate.flatMap { DayDate(iso: $0) }
        let config = RecurConfig(
            frequency: c.frequency,
            interval: c.interval,
            start: start,
            patterns: c.patterns,
            endMode: c.count != nil ? "after_n_occurrences" : end != nil ? "on_date" : "never",
            endOccurrences: c.count,
            endDate: end
        )
        // One more than expected for a bounded schedule, to see that it stops.
        let limit = c.expected.count + (c.count != nil || end != nil ? 1 : 0)
        var cursor = c.from.flatMap { DayDate(iso: $0) } ?? start
        var dates: [String] = []
        while dates.count < limit,
              let next = ScheduleRecurrence.nextOccurrence(config: config, onOrAfter: cursor), next >= cursor {
            dates.append(next.iso)
            cursor = next.adding(days: 1)
        }
        #expect(dates == c.expected)
    }

    /// 31 January and 28 February 2026 are both Saturdays: the clamped date moves
    /// off the weekend like any other, and a skip gets past it.
    @Test(arguments: [
        ("after", "2026-02-02", "2026-03-02"),
        ("before", "2026-01-30", "2026-02-27"),
    ])
    func weekendMoveAppliesToClampedDate(mode: String, january: String, february: String) throws {
        let config = try RecurConfig(
            frequency: .monthly,
            start: #require(DayDate(iso: "2026-01-31")),
            skipWeekend: true,
            weekendSolveMode: mode
        )
        let current = try #require(DayDate(iso: january))
        let skipped = ScheduleRecurrence.nextOccurrence(
            config: config,
            onOrAfter: ScheduleRecurrence.skipSearchStart(from: current, config: config)
        )
        #expect(skipped?.iso == february)
    }
}

struct DayDateTests {
    @Test func invalidInputsReturnNil() {
        #expect(DayDate(iso: "not-a-date") == nil)
        #expect(DayDate(iso: "2026-02-30") == nil)
        #expect(DayDate(iso: "2026-00-10") == nil)
        #expect(DayDate(yyyymmdd: 20_260_230) == nil)
        #expect(DayDate(yyyymmdd: 20_261_301) == nil)
    }

    @Test func parsesLongerISOStrings() {
        #expect(DayDate(iso: "2026-07-17T12:34:56Z")?.iso == "2026-07-17")
    }

    @Test func addingDaysCrossesMonthAndYearBoundaries() {
        #expect(DayDate(year: 2026, month: 1, day: 31).adding(days: 1).iso == "2026-02-01")
        #expect(DayDate(year: 2026, month: 12, day: 31).adding(days: 1).iso == "2027-01-01")
        #expect(DayDate(year: 2024, month: 2, day: 28).adding(days: 1).iso == "2024-02-29")
        #expect(DayDate(year: 2026, month: 3, day: 1).adding(days: -1).iso == "2026-02-28")
    }

    @Test func weekdayOfKnownDate() {
        // 2026-07-17 is a Friday (1 = Sunday ... 7 = Saturday).
        #expect(DayDate(year: 2026, month: 7, day: 17).weekday == 6)
        #expect(DayDate(year: 2026, month: 7, day: 18).isWeekend)
        #expect(DayDate(year: 2026, month: 7, day: 19).isWeekend)
        #expect(!DayDate(year: 2026, month: 7, day: 17).isWeekend)
    }

    @Test func yyyymmddRoundTrip() {
        let d = DayDate(yyyymmdd: 20_260_717)
        #expect(d?.yyyymmdd == 20_260_717)
        #expect(d?.iso == "2026-07-17")
        #expect(DayDate(iso: "2026-07-17")?.yyyymmdd == 20_260_717)
    }

    @Test func comparableOrdering() {
        #expect(DayDate(year: 2026, month: 1, day: 31) < DayDate(year: 2026, month: 2, day: 1))
        #expect(DayDate(year: 2025, month: 12, day: 31) < DayDate(year: 2026, month: 1, day: 1))
    }
}
