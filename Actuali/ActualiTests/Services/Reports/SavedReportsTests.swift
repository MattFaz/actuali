import Foundation
import Testing
@testable import Actuali

/// Mirrors Actua's SavedReportsTest: the rows follow docs/shared-reports-format.md, which both apps share.
struct SavedReportsTests {
    private let now = Date(timeIntervalSince1970: 1_798_000_000.123)
    private let today = DayDate(year: 2026, month: 12, day: 19)

    /// The example in the format document.
    private let example = #"""
    {"v":1,"type":"spending","name":"Dining by payee","range":{"mode":"relative","value":"last-3-months"},
    "accounts":["a1"],"groupBy":"payee","categories":["c1"],"compare":"previous-period",
    "updated":"2026-12-19T11:00:00Z"}
    """#

    private func day(_ ymd: Int) -> DayDate {
        DayDate(yyyymmdd: ymd)!
    }

    private func object(_ json: String?) throws -> [String: Any] {
        let data = try Data(#require(json).utf8)
        return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    @Test func readsTheFormatDocumentsExample() {
        #expect(SavedReports.parse(id: "r1", value: example) == SavedReport(
            id: "r1", type: .spending, name: "Dining by payee", range: .relative(.lastThreeMonths), accountIds: ["a1"],
            groupBy: .payee, categoryIds: ["c1"], comparePrevious: true
        ))
    }

    @Test(arguments: [nil, "", "not json", "[]", #"{"type":"spending"}"#, #"{"v":2,"type":"spending"}"#])
    func deletedUnreadableAndUnknownVersionRowsAreSkipped(row: String?) {
        #expect(SavedReports.parse(id: "r1", value: row) == nil)
    }

    @Test(arguments: [
        #"{"v":1,"type":"year-review","name":"2026"}"#,
        #"{"v":1,"type":"spending","name":"2026","groupBy":"weekday"}"#,
        #"{"v":1,"type":"spending","name":"2026","compare":"last-year"}"#,
        #"{"v":1,"type":"cash-flow","name":"2026","range":{"mode":"relative","value":"last-week"}}"#,
        #"{"v":1,"type":"cash-flow","name":"2026","range":{"mode":"fixed","start":"2026-02-01","end":"2026-01-01"}}"#,
    ])
    func aSetupThisAppDoesNotKnowIsUnavailableAndNeverRewritten(row: String) {
        #expect(SavedReports.parse(id: "r1", value: row) == SavedReport(id: "r1", type: nil, name: "2026"))
        #expect(throws: SavedReports.NotEditable.self) {
            try SavedReports.encode(existing: row, report: SavedReport(id: "r1", type: .spending))
        }
    }

    @Test func aRowInAnUnknownVersionIsNeverRewritten() {
        #expect(throws: SavedReports.NotEditable.self) {
            try SavedReports.encode(existing: #"{"v":2,"type":"spending"}"#, report: SavedReport(id: "r1", type: .spending))
        }
    }

    @Test(arguments: SavedReportType.allCases)
    func everyTypeRoundTripsWithTheFieldsItUses(type: SavedReportType) throws {
        let report = SavedReport(
            id: "r1", type: type, name: "Mine",
            range: type.usesRange ? .fixed(start: day(20_260_101), end: day(20_260_331)) : .relative(.thisMonth),
            accountIds: type.usesAccounts ? ["a1", "a2"] : [], groupBy: type == .spending ? .tag : .category,
            categoryIds: type.usesCategories ? ["c1", "c2"] : [], comparePrevious: type == .spending
        )
        let value = try SavedReports.encode(existing: nil, report: report, now: now)
        #expect(SavedReports.parse(id: "r1", value: value) == report)
        let json = try object(value)
        #expect(json["type"] as? String == type.rawValue)
        #expect(json["v"] as? Int == 1)
        // Whole seconds in UTC, as Actua writes it.
        #expect(json["updated"] as? String == "2026-12-23T04:26:40Z")
    }

    @Test func defaultsAreLeftOutOfANewRow() throws {
        let json = try object(SavedReports.encode(existing: nil, report: SavedReport(id: "r1", type: .spending), now: now))
        #expect(Set(json.keys) == ["v", "type", "range", "groupBy", "updated"])
        #expect(json["groupBy"] as? String == "category")
        #expect(json["range"] as? [String: String] == ["mode": "relative", "value": "this-month"])
    }

    @Test func anEditKeepsUnknownFieldsAndAnUnchangedReportIsNotRewritten() throws {
        let row = #"{"v":1,"type":"top-payees","range":{"mode":"relative","value":"this-month","anchor":"x"},"graph":"bar","compare":"previous-period"}"#
        var report = try #require(SavedReports.parse(id: "r1", value: row))
        #expect(try SavedReports.encode(existing: row, report: report, now: now) == row)

        report.name = "Shops"
        let edited = try SavedReports.encode(existing: row, report: report, now: now)
        let json = try object(edited)
        #expect(json["name"] as? String == "Shops")
        #expect(json["graph"] as? String == "bar")
        #expect(json["compare"] as? String == "previous-period")
        #expect((json["range"] as? [String: String])?["anchor"] == "x")

        report.name = nil
        #expect(try object(SavedReports.encode(existing: edited, report: report, now: now))["name"] == nil)
    }

    @Test func orderFollowsTheLayoutThenUnlistedIdsWithoutDeletedReports() {
        let rows: [String: String?] = ["d": example, "b": example, "gone": nil, "c": #"{"v":9}"#, "a": example]
        let layout = #"{"v":1,"reports":["b","gone","missing","c"]}"#
        #expect(SavedReports.order(rows: rows, layout: layout) == ["b", "missing", "c", "a", "d"])
        #expect(SavedReports.list(rows: rows, layout: layout).reports.map(\.id) == ["b", "a", "d"])
        #expect(SavedReports.order(rows: rows, layout: nil) == ["a", "b", "c", "d"])
    }

    @Test func movingAReportPassesTheNextOneOnScreenAndKeepsHiddenIds() {
        let order = ["a", "hidden", "b", "c"]
        let visible = ["a", "b", "c"]
        #expect(SavedReports.moved(order, visible: visible, id: "a", up: false) == ["hidden", "b", "a", "c"])
        #expect(SavedReports.moved(order, visible: visible, id: "b", up: true) == ["b", "a", "hidden", "c"])
        #expect(SavedReports.moved(order, visible: visible, id: "a", up: true) == nil)
        #expect(SavedReports.moved(order, visible: visible, id: "c", up: false) == nil)
    }

    @Test func aLayoutKeepsUnknownFieldsAndOneInAnUnknownVersionIsLeftAlone() throws {
        let json = try object(SavedReports.encodeLayout(existing: #"{"v":1,"reports":["a"],"pages":2}"#, ids: ["b", "a"]))
        #expect(json["pages"] as? Int == 2)
        #expect(json["reports"] as? [String] == ["b", "a"])
        #expect(try SavedReports.encodeLayout(existing: nil, ids: ["a"]) == #"{"reports":["a"],"v":1}"#)
        #expect(try SavedReports.encodeLayout(existing: #"{"v":2}"#, ids: ["a"]) == nil)
        #expect(!SavedReports.list(rows: [:], layout: #"{"v":2}"#).canReorder)
        #expect(SavedReports.list(rows: [:], layout: nil).canReorder)
    }

    @Test func periodsAndWhatTheyCompareWith() {
        let expected: [SavedReportPeriod: (ClosedRange<DayDate>, ClosedRange<DayDate>)] = [
            .thisMonth: (day(20_261_201)...today, day(20_261_101)...day(20_261_119)),
            .lastMonth: (day(20_261_101)...day(20_261_130), day(20_261_001)...day(20_261_031)),
            .lastThreeMonths: (day(20_261_001)...today, day(20_260_701)...day(20_260_919)),
            .lastTwelveMonths: (day(20_260_101)...today, day(20_250_101)...day(20_251_219)),
            .yearToDate: (day(20_260_101)...today, day(20_250_101)...day(20_251_219)),
        ]
        for period in SavedReportPeriod.allCases {
            let range = SavedReportRange.relative(period)
            #expect(range.resolve(today: today) == expected[period]?.0, "\(period)")
            #expect(range.previous(today: today) == expected[period]?.1, "\(period)")
        }
    }

    @Test func lastMonthFollowsTheMonthStartAndAFixedRangeComparesWithAsManyDaysBeforeIt() {
        var rule = MonthStartRule.calendarMonth
        rule.day = 25
        #expect(SavedReportRange.relative(.lastMonth).resolve(today: today, rule: rule) == day(20_261_025)...day(20_261_124))
        let fixed = SavedReportRange.fixed(start: day(20_260_101), end: day(20_260_131))
        #expect(fixed.resolve(today: today) == day(20_260_101)...day(20_260_131))
        #expect(fixed.previous(today: today) == day(20_251_201)...day(20_251_231))
    }

    @Test func aSummaryNamesTwoAndCountsTheRest() {
        #expect(SavedReportLabels.short([]) == "—")
        #expect(SavedReportLabels.short(["A", "B"]) == "A, B")
        #expect(SavedReportLabels.short(["A", "B", "C", "D"]) == "A, B +2")
    }
}
