import Foundation

enum AskActuali: Equatable {
    enum Filter: Equatable {
        case all, payee(String), category(String)
    }

    enum Period: Equatable {
        case current, previous, comparison
    }

    struct Spending: Equatable {
        var filter: Filter = .all
        var period: Period = .current
        var excluding: String?

        func rows(in transactions: [Transaction], accounts: Set<String>, during range: ClosedRange<DayDate>) -> [Transaction] {
            let dates = range.lowerBound.yyyymmdd...range.upperBound.yyyymmdd
            return transactions.filter { row in
                guard dates.contains(row.date), accounts.contains(row.accountId), !row.isParent, !row.tombstone,
                      row.transferAcct == nil, row.amount < 0 else { return false }
                if let excluding, TagFilter.extractHashtags(from: row.notes ?? "").contains(where: {
                    $0.caseInsensitiveCompare(excluding) == .orderedSame
                }) {
                    return false
                }
                switch filter {
                case .all: return true
                case .payee(let name): return row.payeeName?.caseInsensitiveCompare(name) == .orderedSame
                case .category(let name): return row.categoryName?.caseInsensitiveCompare(name) == .orderedSame
                }
            }.sorted { $0.date > $1.date }
        }

        func periods(today: DayDate, rule: MonthStartRule) -> [ClosedRange<DayDate>] {
            let (priorStart, priorEnd) = rule.range(relativeTo: today.utcDate, first: -1, last: -1)
            let previous = DayDate.today(calendar: MonthStartRule.calendar, now: priorStart)...DayDate.today(calendar: MonthStartRule.calendar, now: priorEnd)
            let start = previous.upperBound.adding(days: 1)
            switch period {
            case .current: return [start...today]
            case .previous: return [previous]
            case .comparison:
                let cutoff = min(previous.upperBound, previous.lowerBound.adding(days: start.days(until: today)))
                return [start...today, previous.lowerBound...cutoff]
            }
        }
    }

    case spending(Spending), bills, subscriptions, afford(cents: Int)

    static func purchase(_ value: String, format: ActualNumberFormat, currency: String) -> AskActuali? {
        if let symbol = value.first, !symbol.isNumber {
            let code = currency.uppercased()
            guard (symbol == "$" && ["USD", "AUD", "NZD", "CAD", "SGD", "HKD", "MXN"].contains(code)) || (symbol == "£" && code == "GBP") || (symbol == "€" && code == "EUR") else { return nil }
        }
        guard value.wholeMatch(of: /[$£€]?\d+(?:[.,]\d+)*/) != nil,
              let amount = AmountParser.parse(value, numberFormat: format),
              let cents = Transaction.cents(fromDollars: amount), cents > 0,
              abs(amount * 100 - Double(cents)) < 0.0001 else { return nil }
        return .afford(cents: cents)
    }

    static func categoryName(_ name: String, in names: [String]) -> String? {
        let lower = name.lowercased()
        let plural = lower.hasSuffix("y") ? String(lower.dropLast()) + "ies" : lower + "s"
        return names.first { $0.lowercased() == lower } ?? names.first { $0.lowercased() == plural }
    }

    static func validQuestion(_ input: String) -> String? {
        let question = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty, question.unicodeScalars.count <= 200 else { return nil }
        return question
    }

    static func questionTags(_ question: String) -> [String] {
        // In a question, sentence punctuation can follow a tag anywhere.
        let punctuation = CharacterSet(charactersIn: ".,;:!?)]}\"'”’")
        return TagFilter.extractHashtags(from: question).compactMap { tag in
            let name = tag.dropFirst().trimmingCharacters(in: punctuation)
            return name.isEmpty ? nil : "#" + name
        }
    }

    /// A complete question can be answered locally even with a provider selected.
    /// Keep follow-ups and filters out of this path so they retain their context.
    static func monthlyTotal(_ question: String) -> AskActuali? {
        let text = question.lowercased().trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "?")))
        if text == "how much did i spend compared to last month" {
            return .spending(.init(period: .comparison))
        }
        guard let match = text.wholeMatch(of: /(?:how much did i spend|what did i spend|what have i spent|how much have i spent|total spending|spending|show me my expenses for) (last|this) month/) else { return nil }
        return .spending(.init(period: match.1 == "last" ? .previous : .current))
    }

    /// Limited offline mode when no AI provider is available.
    static func parse(
        _ question: String, after last: AskActuali?, format: ActualNumberFormat, currency: String,
        categoryNames: [String] = []
    ) -> AskActuali? {
        guard let question = validQuestion(question) else { return nil }
        var text = question.lowercased().trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "?")))
        switch text {
        case "bills", "upcoming bills", "what bills are coming up", "what bills are due": return .bills
        case "subscriptions", "what are my subscriptions", "show my subscriptions": return .subscriptions
        default: break
        }
        if text.hasPrefix("can i afford ") {
            return purchase(String(text.dropFirst("can i afford ".count)), format: format, currency: currency)
        }

        let prior: Spending? = if case .spending(let spending) = last {
            spending
        } else {
            nil
        }
        var query = prior ?? Spending()
        if text.hasPrefix("what about ") {
            text.removeFirst("what about ".count)
        }
        if text == "compare" || text == "compare months" {
            query.period = .comparison
            return .spending(query)
        }
        var tag: String?
        if let match = text.firstMatch(of: /(?:^| )(?:without|excluding|exclude) (#[^\s#]+)$/) {
            guard let excluded = questionTags(String(match.1)).first else { return nil }
            tag = excluded
            text.removeSubrange(match.range)
        }
        if let comparison = text.wholeMatch(of: /compare (last|this) month(?:['’]?s)? (?:and|with|vs|to) (last|this) month(?:['’]?s)?(?: (.+))?/),
           comparison.1 != comparison.2 {
            guard let subject = comparison.3 else {
                query.period = .comparison
                if let tag {
                    query.excluding = tag
                }
                return .spending(query)
            }
            if let category = subject.wholeMatch(of: /(.+) spend(?:ing)?/) {
                let name = String(category.1)
                let resolved = categoryName(name, in: categoryNames)?.lowercased() ?? name
                return .spending(.init(filter: .category(resolved), period: .comparison, excluding: tag))
            }
            guard subject.hasPrefix("spending on ") || subject.hasPrefix("spending at ") else { return nil }
            text = "compare " + subject
        }
        var period: Period?
        for (phrase, value) in [("last month", Period.previous), ("this month", .current)] {
            if text == phrase || text.hasSuffix(" " + phrase) {
                period = value
                text.removeLast(phrase.count)
                text = text.trimmingCharacters(in: .whitespaces)
                break
            }
        }
        if !text.isEmpty {
            guard let match = text.wholeMatch(of: /(?:how much did i spend|spending|compare spending)(?: (at|on) (.+))?/) else { return nil }
            query = Spending()
            if let name = match.2 {
                let subject = String(name)
                query.filter = match.1 == "at" ? .payee(subject) : .category(categoryName(subject, in: categoryNames)?.lowercased() ?? subject)
            }
            if text.hasPrefix("compare") {
                guard period == nil else { return nil }
                query.period = .comparison
            }
        } else if prior == nil || (period == nil && tag == nil) {
            return nil
        }
        if let tag {
            query.excluding = tag
        }
        if let period {
            query.period = period
        }
        return .spending(query)
    }

    static func upcoming(_ items: [BillCalendarItem], accounts: Set<String>, transfers: Set<String>,
                         today: DayDate, recurringOnly: Bool) -> [BillCalendarItem] {
        let window = today...today.adding(days: 29)
        return items.filter { item in
            guard window.contains(item.date), item.amount < 0, item.status != .paid, item.status != .completed,
                  let schedule = item.scheduleSummary, let account = schedule.accountId, accounts.contains(account),
                  let next = schedule.nextDate, next <= item.date,
                  schedule.payeeId.map(transfers.contains) != true else { return false }
            return !recurringOnly || schedule.isRecurring
        }.sorted { $0.date < $1.date }
    }
}

extension AskActuali {
    struct Source: Identifiable {
        let id: String
        let title: String
        let detail: String
        let cents: Int
    }

    struct Subtotal {
        let title: String
        let sources: [Source]
        var cents: Int {
            sources.reduce(0) { $0 + $1.cents }
        }
    }

    struct Answer: Identifiable {
        let id = UUID()
        let query: AskActuali
        let groups: [Subtotal]

        var result: Int {
            let first = groups[0].cents
            switch query {
            case .spending: return groups.count == 2 ? first - groups[1].cents : first
            case .afford(let cents): return first - groups[1].cents - cents
            case .subscriptions, .bills: return first
            }
        }
    }

    struct Snapshot {
        let today: DayDate
        let transactions: [Transaction]
        let accounts: [Account]
        let bills: [BillCalendarItem]
        let transfers: Set<String>
        var monthStartRule: MonthStartRule = .calendarMonth

        func answer(_ query: AskActuali) -> Answer {
            let onBudget = accounts.filter { !$0.offBudget }
            let names = Dictionary(uniqueKeysWithValues: onBudget.map { ($0.id, $0.name) })
            let ids = Set(names.keys)
            if case .spending(let spending) = query {
                let groups = spending.periods(today: today, rule: monthStartRule).map { period in
                    let rows = spending.rows(in: transactions, accounts: ids, during: period)
                    let sources = rows.map { row in
                        Source(id: row.id, title: row.payeeName ?? String(localized: "No payee"),
                               detail: [row.dateFormatted, names[row.accountId], row.categoryName, row.notes.map { PurchaseNote($0).userText }].compactMap(\.self).joined(separator: " · "),
                               cents: -row.amount)
                    }
                    return Subtotal(title: "\(period.lowerBound.displayText) – \(period.upperBound.displayText)", sources: sources)
                }
                return Answer(query: query, groups: groups)
            }
            let active = onBudget.filter { !$0.closed }
            let upcoming = AskActuali.upcoming(bills, accounts: Set(active.map(\.id)), transfers: transfers,
                                               today: today, recurringOnly: query == .subscriptions)
            var groups = [Subtotal(title: "\(today.displayText) – \(today.adding(days: 29).displayText)", sources: upcoming.map {
                Source(id: $0.id, title: $0.title, detail: [$0.date.displayText, $0.accountName].compactMap(\.self).joined(separator: " · "), cents: -$0.amount)
            })]
            if case .afford = query {
                // Account.balance also includes future-dated entries. Start from today's ledger instead.
                var balances: [String: Int] = [:]
                for row in transactions where row.date <= today.yyyymmdd && !row.tombstone && !row.isParent {
                    balances[row.accountId, default: 0] += row.amount
                }
                groups.insert(Subtotal(title: String(localized: "Balance"), sources: active.map {
                    Source(id: $0.id, title: $0.name, detail: today.displayText, cents: balances[$0.id, default: 0])
                }), at: 0)
            }
            return Answer(query: query, groups: groups)
        }
    }
}
