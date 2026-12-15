import Foundation

/// Only these filters can be requested. The model has no database handle or write operations.
struct ReportLookup: Codable, Equatable, Sendable {
    var includePlanning = false
    var start = ""
    var end = ""
    var payee = ""
    var category = ""
    var exclude = ""

    func periods(today: DayDate, rule: MonthStartRule) -> [ClosedRange<DayDate>]? {
        if start.isEmpty, end.isEmpty {
            return AskActuali.Spending(period: .comparison).periods(today: today, rule: rule)
        }
        guard start.count == 10, end.count == 10,
              let first = DayDate(iso: start), let last = DayDate(iso: end),
              first.year >= 1900, first <= last, last <= today, first.iso == start, last.iso == end else { return nil }
        let before = first.adding(days: -1)
        let prior = first.day == 1 && last.day == DayDate.lastDay(year: last.year, month: last.month)
            ? first.adding(months: -(12 * (last.year - first.year) + last.month - first.month + 1))
            : before.adding(days: -first.days(until: last))
        return [first...last, prior...before]
    }

    func matches(_ row: Transaction, access: AIDataAccess) -> Bool {
        let merchant = access.allows(.reportPayees) ? row.payeeName ?? "" : ""
        let group = access.allows(.reportCategories) ? row.categoryName ?? "" : ""
        return (payee.isEmpty || merchant.localizedStandardContains(payee))
            && (category.isEmpty || group.localizedStandardContains(category))
            && (exclude.isEmpty || !(merchant.localizedStandardContains(exclude) || group.localizedStandardContains(exclude)))
    }
}

/// Local report inputs. Only the bounded, permission-filtered projection enters AIContext.
struct AIReport: Sendable {
    let currency: String
    let period: String
    let current: [Transaction]
    let previous: [Transaction]
    var budgets: [CategoryBudget] = []
    var balances: [Int] = []
    var payments: [BillCalendarItem] = []
    var merchants: [String: String] = [:]
    var questions: [String] = []
    var planning = false

    var spending: MonthlyReview.Comparison {
        MonthlyReview.Comparison(current: current.filter { $0.amount < 0 }, previous: previous.filter { $0.amount < 0 }, expenses: true)
    }

    func facts(_ access: AIDataAccess) -> [AIData: [String]] {
        var lines = [AIData: [String]]()
        let payees = access.allows(.reportPayees)
        let categories = access.allows(.reportCategories)
        let totals = !planning && access.allows(.cashFlow)
        func money(_ cents: Int) -> String {
            NSDecimalNumber(decimal: Decimal(cents) / 100).stringValue
        }
        func quote(_ name: String) -> String {
            String(reflecting: String(name.prefix(48)))
        }
        if totals, current.isEmpty, previous.isEmpty {
            lines[.cashFlow] = ["No matching activity for \(period). Ask for clarification instead of reporting a zero total."]
        } else if totals {
            let income = MonthlyReview.Comparison(current: current.filter { $0.amount > 0 }, previous: previous.filter { $0.amount > 0 })
            let outflows = spending
            let net = MonthlyReview.Comparison(current: current, previous: previous)
            lines[.cashFlow] = ["\(period). Matches \(current.count), prior \(previous.count).",
                                "Income \(money(income.amount)) prior \(money(income.priorAmount)) change \(money(income.change))",
                                "Total spent in selected period: \(currency) \(money(outflows.amount)). Prior spending: \(money(outflows.priorAmount)). Spending change: \(money(outflows.change)).",
                                "Net \(money(net.amount)) prior \(money(net.priorAmount)) change \(money(net.change))"]
        }

        func drivers(_ key: KeyPath<Transaction, String?>) -> [String] {
            func grouped(_ rows: [Transaction]) -> [String: Int] {
                var result: [String: Int] = [:]
                for row in rows {
                    if let name = row[keyPath: key] {
                        result[name, default: 0] += row.amount
                    }
                }
                return result
            }
            let now = grouped(current), before = grouped(previous)
            let names = Set(now.keys).union(before.keys)
            func delta(_ name: String) -> Int {
                now[name, default: 0] - before[name, default: 0]
            }
            return names.sorted { abs(delta($0)) == abs(delta($1)) ? $0 < $1 : abs(delta($0)) > abs(delta($1)) }
                .prefix(6).map { name in
                    guard totals else { return quote(name) }
                    return "\(quote(name)) net \(money(now[name, default: 0])) prior \(money(before[name, default: 0])) change \(money(delta(name)))"
                }
        }
        if payees {
            lines[.reportPayees] = drivers(\.payeeName)
        }
        if categories {
            lines[.reportCategories] = drivers(\.categoryName)
        }
        if !planning, access.allows(.reportTransactions) {
            func samples(_ rows: [Transaction]) -> [String] {
                rows.sorted { abs($0.amount) > abs($1.amount) }.prefix(5).map { row in
                    var fields = [String(row.date), money(row.amount)]
                    if payees, let name = row.payeeName {
                        fields.append(quote(name))
                    }
                    if categories, let name = row.categoryName {
                        fields.append(quote(name))
                    }
                    return fields.joined(separator: " ")
                }
            }
            lines[.reportTransactions] = samples(current) + samples(previous)
        }
        if access.allows(.balances), !balances.isEmpty {
            lines[.balances] = ["Active accounts total today \(money(balances.reduce(0,+)))"] + balances.prefix(8).map(money)
        }
        if access.allows(.allocations) {
            lines[.allocations] = budgets.filter { !$0.isEffectivelyHidden }.sorted {
                if $0.isGoalUnderfunded != $1.isGoalUnderfunded {
                    return $0.isGoalUnderfunded
                }
                return $0.available < $1.available
            }.prefix(8).map { row in
                let name = categories ? quote(row.categoryName) : ""
                let goal = row.goal.map { " target \(money($0)) underfunded \(row.isGoalUnderfunded)" } ?? ""
                return "\(row.month) \(name) allocated \(money(row.budgeted)) available \(money(row.available))\(goal)"
            }
        }
        if access.allows(.payments), !payments.isEmpty {
            lines[.payments] = ["Next 30 days total \(money(payments.reduce(0) { $0 + $1.amount }))"] + payments.prefix(8).map { item in
                let name = payees ? item.scheduleSummary?.payeeId.flatMap { merchants[$0] }.map(quote) ?? "" : ""
                return "\(item.date.iso) \(money(item.amount)) \(name) recurring=\(item.scheduleSummary?.isRecurring == true)"
            }
        }
        if access.allows(.recentQuestions) {
            lines[.recentQuestions] = questions.suffix(3).map { String(reflecting: $0) }
        }
        return lines.filter { !$0.value.isEmpty }
    }
}

extension AIDataAccess {
    var allowsReportData: Bool {
        feature.optional.contains { $0 != .recentQuestions && allows($0) }
    }
}

extension AIContext {
    var reportText: String {
        PromptText {
            if let reportCurrency {
                "Currency \(reportCurrency)"
            }
            for kind in feature.optional {
                if let lines = report[kind], !lines.isEmpty {
                    "\(kind.rawValue):"
                    lines
                }
            }
        }.text
    }
}

extension AskActuali.Snapshot {
    @concurrent
    func report(for lookup: ReportLookup, access: AIDataAccess, currency: String, questions: [String]) async throws -> AIReport {
        guard let periods = lookup.periods(today: today, rule: monthStartRule),
              lookup.payee.isEmpty || access.allows(.reportPayees),
              lookup.category.isEmpty || access.allows(.reportCategories),
              lookup.exclude.isEmpty || access.allows(.reportPayees) || access.allows(.reportCategories) else { throw LLMError.invalidResponse }
        guard access.allows(.cashFlow) || access.allows(.reportTransactions) || access.allows(.reportCategories) || access.allows(.reportPayees) else {
            return AIReport(currency: currency, period: "", current: [], previous: [], questions: questions)
        }
        let ids = Set(accounts.filter { !$0.offBudget }.map(\.id))
        let rows = transactions.filter { row in
            ids.contains(row.accountId) && !row.tombstone && !row.isParent && row.transferAcct == nil
                && row.date >= periods[1].lowerBound.yyyymmdd && row.date <= periods[0].upperBound.yyyymmdd
                && lookup.matches(row, access: access)
        }
        func selected(_ range: ClosedRange<DayDate>) -> [Transaction] {
            rows.filter { (range.lowerBound.yyyymmdd...range.upperBound.yyyymmdd).contains($0.date) }
        }
        let dates = periods.map { "\($0.lowerBound.iso) to \($0.upperBound.iso)" }.joined(separator: " vs ")
        let filters = [lookup.payee, lookup.category, lookup.exclude].map { String(reflecting: $0) }.joined(separator: ", ")
        return AIReport(currency: currency, period: "\(dates); payee, category, exclusion: \(filters)",
                        current: selected(periods[0]), previous: selected(periods[1]), questions: questions)
    }
}

extension LLMClient {
    /// Apple can fail on the first generation while the local model warms up.
    /// Never repeat a billable request or retry a refusal.
    func completeReport(_ prompt: AIPrompt, provider: LLMProvider) async throws -> AIReply {
        do {
            return try await complete(prompt)
        } catch LLMError.invalidResponse where provider.isOnDevice {
            try Task.checkCancellation()
            return try await complete(prompt)
        }
    }
}
