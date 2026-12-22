import Foundation

/// The report types shared with Actua, by their key in docs/shared-reports-format.md.
enum SavedReportType: String, CaseIterable, Identifiable, Sendable {
    case cashFlow = "cash-flow"
    case spending
    case categoryTrend = "category-trend"
    case spendingCalendar = "spending-calendar"
    case topPayees = "top-payees"
    case netWorth = "net-worth"
    case balanceForecast = "balance-forecast"
    case budgetPace = "budget-pace"

    var id: Self {
        self
    }

    /// The other types always show this month or the last 12.
    var usesRange: Bool {
        [.cashFlow, .spending, .topPayees].contains(self)
    }

    var usesAccounts: Bool {
        self != .budgetPace
    }

    var usesCategories: Bool {
        [.spending, .categoryTrend, .spendingCalendar, .topPayees].contains(self)
    }
}

enum SavedReportPeriod: String, CaseIterable, Identifiable, Sendable {
    case thisMonth = "this-month"
    case lastMonth = "last-month"
    case lastThreeMonths = "last-3-months"
    case lastTwelveMonths = "last-12-months"
    case yearToDate = "year-to-date"

    var id: Self {
        self
    }
}

enum SavedReportRange: Hashable, Sendable {
    case relative(SavedReportPeriod)
    /// Both days included.
    case fixed(start: DayDate, end: DayDate)

    /// Months follow the month start setting, as in the rest of Insights.
    func resolve(today: DayDate, rule: MonthStartRule = .calendarMonth) -> ClosedRange<DayDate> {
        let months = InsightsMonths(rule: rule)
        switch self {
        case .relative(.thisMonth): return InsightsPeriod.thisMonth.range(today: today, rule: rule)
        case .relative(.lastMonth): return months.period(-1, from: today)
        case .relative(.lastThreeMonths): return InsightsPeriod.lastThreeMonths.range(today: today, rule: rule)
        case .relative(.lastTwelveMonths): return months.period(-11, from: today).lowerBound...today
        case .relative(.yearToDate): return InsightsPeriod.yearToDate.range(today: today, rule: rule)
        case .fixed(let start, let end): return start...end
        }
    }

    /// The span the report compares with.
    func previous(today: DayDate, rule: MonthStartRule = .calendarMonth) -> ClosedRange<DayDate> {
        let months = InsightsMonths(rule: rule)
        switch self {
        case .relative(.thisMonth): return InsightsPeriod.thisMonth.previous(today: today, rule: rule)
        // A whole month compares with the whole month before it, however long each is.
        case .relative(.lastMonth): return months.period(-2, from: today)
        case .relative(.lastThreeMonths): return InsightsPeriod.lastThreeMonths.previous(today: today, rule: rule)
        case .relative(.lastTwelveMonths):
            return months.period(-23, from: today).lowerBound...today.adding(months: -12)
        case .relative(.yearToDate): return InsightsPeriod.yearToDate.previous(today: today, rule: rule)
        // The same number of days, ending the day before the range starts.
        case .fixed(let start, let end):
            return start.adding(days: -(start.days(until: end) + 1))...start.adding(days: -1)
        }
    }
}

/// One saved Insights report.
struct SavedReport: Equatable, Identifiable, Sendable {
    let id: String
    /// Nil when the row holds something this app can't draw: a type, period,
    /// grouping or comparison it doesn't know.
    var type: SavedReportType?
    /// Nil shows the type's own title.
    var name: String?
    var range = SavedReportRange.relative(.thisMonth)
    /// Empty means every on-budget account, or every account for net worth.
    var accountIds: [String] = []
    var groupBy = InsightsGroupBy.category
    /// Empty means all spending. A category trend shows the first one.
    var categoryIds: [String] = []
    var comparePrevious = false
}

struct SavedReportList: Equatable, Sendable {
    var reports: [SavedReport] = []
    /// False when the order was written in a format version this app doesn't know.
    var canReorder = true
}

/// Saved reports in the budget's synced `preferences` table, shared with Actua
/// (docs/shared-reports-format.md): one row `actuali:report:<uuid>` per report
/// and one for their order. Rows are passed around as report id to raw value;
/// a deleted report's value is nil.
enum SavedReports {
    static let prefix = "actuali:report:"
    static let layoutKey = "actuali:report_layout"
    private static let version = 1
    private static let comparePrevious = "previous-period"

    /// The row can't be edited here without losing what another app wrote.
    struct NotEditable: LocalizedError {
        var errorDescription: String? {
            String(localized: "This version of Actuali can’t show this report.")
        }
    }

    /// Nil for a deleted or unreadable row, or one in a version this app doesn't know.
    static func parse(id: String, value: String?) -> SavedReport? {
        guard let object = versioned(value) else { return nil }
        let name = text(object["name"])
        let unavailable = SavedReport(id: id, type: nil, name: name)
        guard let type = text(object["type"]).flatMap(SavedReportType.init) else { return unavailable }
        var report = SavedReport(id: id, type: type, name: name)
        if type.usesRange, let raw = present(object["range"]) {
            guard let range = range(raw) else { return unavailable }
            report.range = range
        }
        if type == .spending {
            if let raw = present(object["groupBy"]) {
                guard let groupBy = text(raw).flatMap(InsightsGroupBy.init) else { return unavailable }
                report.groupBy = groupBy
            }
            if let raw = present(object["compare"]) {
                guard text(raw) == comparePrevious else { return unavailable }
                report.comparePrevious = true
            }
        }
        if type.usesAccounts {
            report.accountIds = strings(object["accounts"])
        }
        if type.usesCategories {
            report.categoryIds = strings(object["categories"])
        }
        return report
    }

    /// The row value after saving `report` over `existing`. Only the fields
    /// that changed are touched, so anything this app doesn't know is kept;
    /// an unchanged report returns `existing` as it was.
    static func encode(existing: String?, report: SavedReport, now: Date = Date()) throws -> String {
        guard let type = report.type else { throw NotEditable() }
        var current: SavedReport?
        var object: [String: Any] = ["v": version, "type": type.rawValue]
        if let existing {
            current = parse(id: report.id, value: existing)
            guard current?.type == type, let row = versioned(existing) else { throw NotEditable() }
            if current == report {
                return existing
            }
            object = row
        }
        if current?.name != report.name {
            object["name"] = report.name
        }
        if type.usesRange, current?.range != report.range {
            object["range"] = encode(report.range)
        }
        if type.usesAccounts, current?.accountIds != report.accountIds {
            object["accounts"] = report.accountIds.isEmpty ? nil : report.accountIds
        }
        if type.usesCategories, current?.categoryIds != report.categoryIds {
            object["categories"] = report.categoryIds.isEmpty ? nil : report.categoryIds
        }
        if type == .spending {
            if current?.groupBy != report.groupBy {
                object["groupBy"] = report.groupBy.rawValue
            }
            if current?.comparePrevious != report.comparePrevious {
                object["compare"] = report.comparePrevious ? comparePrevious : nil
            }
        }
        object["updated"] = now.formatted(.iso8601)
        return try json(object)
    }

    static func list(rows: [String: String?], layout: String?) -> SavedReportList {
        SavedReportList(
            reports: order(rows: rows, layout: layout).compactMap { parse(id: $0, value: rows[$0] ?? nil) },
            canReorder: canWriteLayout(layout)
        )
    }

    /// Every report id in order: the layout's, then the ones it doesn't list by
    /// id. Ids whose row this app can't read, or hasn't received yet, are kept;
    /// deleted ones are dropped.
    static func order(rows: [String: String?], layout: String?) -> [String] {
        let listed = strings(versioned(layout)?["reports"])
        return unique(listed + rows.keys.sorted()).filter { id in
            guard let row = rows[id] else { return true }
            return row != nil
        }
    }

    /// `order` with `id` moved past the next report on screen in that
    /// direction, or nil if there is none.
    static func moved(_ order: [String], visible: [String], id: String, up: Bool) -> [String]? {
        guard let position = visible.firstIndex(of: id) else { return nil }
        let next = up ? position - 1 : position + 1
        guard visible.indices.contains(next) else { return nil }
        var order = order.filter { $0 != id }
        guard let target = order.firstIndex(of: visible[next]) else { return nil }
        order.insert(id, at: up ? target : target + 1)
        return order
    }

    /// The layout row's value for `ids`, or nil when the existing row is in a
    /// version this app doesn't know.
    static func encodeLayout(existing: String?, ids: [String]) throws -> String? {
        guard canWriteLayout(existing) else { return nil }
        var object = versioned(existing) ?? ["v": version]
        object["reports"] = ids
        return try json(object)
    }

    private static func canWriteLayout(_ existing: String?) -> Bool {
        existing == nil || versioned(existing) != nil
    }

    // MARK: - JSON

    private static func versioned(_ value: String?) -> [String: Any]? {
        guard let value, let object = try? JSONSerialization.jsonObject(with: Data(value.utf8)) as? [String: Any],
              (object["v"] as? NSNumber)?.doubleValue == Double(version) else { return nil }
        return object
    }

    private static func json(_ object: [String: Any]) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
        return String(decoding: data, as: UTF8.self)
    }

    /// Nil for a missing field or a JSON null.
    private static func present(_ value: Any?) -> Any? {
        value is NSNull ? nil : value
    }

    private static func text(_ value: Any?) -> String? {
        guard let text = value as? String, !text.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        return text
    }

    private static func strings(_ value: Any?) -> [String] {
        unique((value as? [Any] ?? []).compactMap(text))
    }

    private static func unique(_ ids: [String]) -> [String] {
        var seen = Set<String>()
        return ids.filter { seen.insert($0).inserted }
    }

    /// Nil for a range this app doesn't know.
    private static func range(_ value: Any) -> SavedReportRange? {
        guard let object = value as? [String: Any] else { return nil }
        switch text(object["mode"]) {
        case "relative":
            return text(object["value"]).flatMap(SavedReportPeriod.init).map(SavedReportRange.relative)
        case "fixed":
            guard let start = text(object["start"]).flatMap(DayDate.init(iso:)),
                  let end = text(object["end"]).flatMap(DayDate.init(iso:)), start <= end else { return nil }
            return .fixed(start: start, end: end)
        default:
            return nil
        }
    }

    private static func encode(_ range: SavedReportRange) -> [String: String] {
        switch range {
        case .relative(let period): ["mode": "relative", "value": period.rawValue]
        case .fixed(let start, let end): ["mode": "fixed", "start": start.iso, "end": end.iso]
        }
    }
}

/// What a saved report shows.
enum SavedReportResult: Equatable, Sendable {
    case cashFlow(InsightsCashFlow, months: [InsightsMonthFlow])
    case spending(InsightsSpending)
    case trend(InsightsTrend)
    case calendar([InsightsDay])
    case payees([InsightsSlice])
    case netWorth(InsightsNetWorth)
    case forecast(InsightsForecast)
    case pace(InsightsOverview)
}

extension InsightsEngine {
    /// Nil for a report this app can't draw.
    func result(for report: SavedReport) -> SavedReportResult? {
        guard let type = report.type else { return nil }
        // The trend picks its category itself.
        let engine = narrowed(accountIds: report.accountIds, categoryIds: type == .categoryTrend ? [] : report.categoryIds)
        let range = report.range.resolve(today: today, rule: months.rule)
        switch type {
        case .cashFlow: return .cashFlow(engine.cashFlow(range), months: engine.monthFlows(count: 6))
        case .spending:
            let previous = report.comparePrevious ? report.range.previous(today: today, rule: months.rule) : nil
            return .spending(engine.spending(range, previous: previous, by: report.groupBy))
        case .categoryTrend: return .trend(engine.trend(categoryId: report.categoryIds.first))
        case .spendingCalendar: return .calendar(engine.heatmap(month: today))
        case .topPayees: return .payees(engine.topPayees(range))
        case .netWorth: return .netWorth(engine.netWorth())
        case .balanceForecast: return .forecast(engine.forecast())
        case .budgetPace: return .pace(engine.overview(.thisMonth))
        }
    }
}
