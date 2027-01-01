import Foundation

struct MonthlyReview {
    static func isFuture(_ month: String, today: DayDate, months: BudgetMonths = .calendar) -> Bool {
        month > months.monthKey(of: today.yyyymmdd)
    }

    @MainActor
    final class RowCache {
        private weak var database: AnyObject?
        private var version: Int?
        private var rows: [Transaction] = []

        func transactions(for source: AnyObject, version: Int, load: () async throws -> [Transaction]) async throws -> [Transaction] {
            if database === source, self.version == version {
                return rows
            }
            let result = try await load()
            try Task.checkCancellation()
            database = source
            self.version = version
            rows = result
            return result
        }
    }

    struct Comparison {
        let current: [Transaction]
        let previous: [Transaction]
        let amount: Int
        let priorAmount: Int
        var change: Int {
            amount - priorAmount
        }

        init(current: [Transaction], previous: [Transaction], expenses: Bool = false) {
            self.current = current
            self.previous = previous
            let sign = expenses ? -1 : 1
            amount = current.reduce(0) { $0 + $1.amount } * sign
            priorAmount = previous.reduce(0) { $0 + $1.amount } * sign
        }
    }

    struct Driver: Identifiable {
        let id: String?
        let name: String?
        let comparison: Comparison
    }

    let through: DayDate?
    let priorThrough: DayDate?
    let income: Comparison
    let expenses: Comparison
    let net: Comparison
    let drivers: [Driver]
    let goals: [CategoryBudget]

    init(month: String, today: DayDate = .today(), transactions: [Transaction], offBudgetAccountIds: Set<String>,
         categories: [CategoryBudget], months: BudgetMonths = .calendar) {
        let prior = BudgetMonthMath.prevMonth(month)
        let selectedDates = months.dates(in: BudgetMonthMath.monthInt(month))
        let priorDates = months.dates(in: BudgetMonthMath.monthInt(prior))
        // Completed months keep their full totals. As many days into the month before; March 31 stops at February's end.
        let cutoff = month == months.monthKey(of: today.yyyymmdd) ? today : nil
        var priorCutoff: DayDate?
        if let cutoff, let period = months.period(month), let before = months.period(prior) {
            priorCutoff = min(before.lowerBound.adding(days: period.lowerBound.days(until: cutoff)), before.upperBound)
        }
        through = cutoff
        priorThrough = priorCutoff
        let rows = CashFlowEngine.eligibleTransactions(transactions.filter {
            guard !$0.isParent else { return false }
            if selectedDates.contains($0.date) {
                return $0.date <= (cutoff?.yyyymmdd ?? .max)
            }
            return priorDates.contains($0.date) && $0.date <= (priorCutoff?.yyyymmdd ?? .max)
        }, offBudgetAccountIds: offBudgetAccountIds).sorted { $0.date > $1.date }
        let current = rows.filter { selectedDates.contains($0.date) }
        let previous = rows.filter { priorDates.contains($0.date) }
        net = Comparison(current: current, previous: previous)
        income = Comparison(current: current.filter { $0.amount > 0 }, previous: previous.filter { $0.amount > 0 })
        expenses = Comparison(current: current.filter { $0.amount < 0 }, previous: previous.filter { $0.amount < 0 }, expenses: true)

        let now = Dictionary(grouping: current, by: \.categoryId)
        let before = Dictionary(grouping: previous, by: \.categoryId)
        drivers = Set(now.keys).union(before.keys).compactMap { id -> Driver? in
            let comparison = Comparison(current: now[id] ?? [], previous: before[id] ?? [])
            guard comparison.change != 0 else { return nil }
            let name = comparison.current.first?.categoryName ?? comparison.previous.first?.categoryName
            return Driver(id: id, name: name, comparison: comparison)
        }.sorted {
            if abs($0.comparison.change) == abs($1.comparison.change) {
                return ($0.id ?? "") < ($1.id ?? "")
            }
            return abs($0.comparison.change) > abs($1.comparison.change)
        }
        goals = categories.filter { $0.month == month && $0.goal != nil && !$0.isEffectivelyHidden }
    }
}
