import Foundation

struct MonthlyReview {
    static func isFuture(_ month: String, today: DayDate) -> Bool {
        BudgetMonthMath.monthInt(month) > today.yyyymmdd / 100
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
    let income: Comparison
    let expenses: Comparison
    let net: Comparison
    let drivers: [Driver]
    let goals: [CategoryBudget]

    init(month: String, today: DayDate = .today(), transactions: [Transaction], offBudgetAccountIds: Set<String>, categories: [CategoryBudget]) {
        let selected = BudgetMonthMath.monthInt(month)
        let prior = BudgetMonthMath.monthInt(BudgetMonthMath.prevMonth(month))
        // Completed months keep their full totals. DayDate clamps March 31 to February's end.
        let cutoff = selected == today.yyyymmdd / 100 ? today : nil
        through = cutoff
        let priorCutoff = cutoff?.adding(months: -1)
        let rows = CashFlowEngine.eligibleTransactions(transactions.filter {
            let period = $0.date / 100
            guard !$0.isParent else { return false }
            if period == selected {
                return $0.date <= (cutoff?.yyyymmdd ?? .max)
            }
            return period == prior && $0.date <= (priorCutoff?.yyyymmdd ?? .max)
        }, offBudgetAccountIds: offBudgetAccountIds).sorted { $0.date > $1.date }
        let current = rows.filter { $0.date / 100 == selected }
        let previous = rows.filter { $0.date / 100 == prior }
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
