import Foundation

struct MonthlyReview {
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

    let income: Comparison
    let expenses: Comparison
    let net: Comparison
    let drivers: [Driver]
    let goals: [CategoryBudget]

    init(month: String, transactions: [Transaction], offBudgetAccountIds: Set<String>, categories: [CategoryBudget]) {
        let selected = BudgetMonthMath.monthInt(month)
        let prior = BudgetMonthMath.monthInt(BudgetMonthMath.prevMonth(month))
        let rows = CashFlowEngine.eligibleTransactions(transactions.filter {
            let period = $0.date / 100
            return (period == selected || period == prior) && !$0.isParent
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
