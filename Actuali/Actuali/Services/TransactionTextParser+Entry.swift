import Foundation

extension TransactionTextParser {
    @MainActor
    static func draft(_ text: String, in store: BudgetStore) -> TransactionPrefill {
        draft(text, accounts: store.accounts, categories: store.categoryGroups.filter { !$0.hidden }.flatMap(\.categories), budgetId: store.currentBudgetId)
    }

    // ponytail: shortcut: English clause markers. Add localized grammars as examples become available.
    static func draft(_ text: String, accounts: [Account], categories: [Category], budgetId: String? = nil, now: Date = Date()) -> TransactionPrefill {
        func clean(_ value: some StringProtocol) -> String {
            String(value).trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ",;:.")))
        }
        func uniqueId<T: Identifiable>(_ name: String, in items: [T], named: KeyPath<T, String>) -> T.ID? {
            let matches = items.filter { $0[keyPath: named].caseInsensitiveCompare(name) == .orderedSame }
            return matches.count == 1 ? matches[0].id : nil
        }
        let visible = categories.filter { !$0.hidden }
        func category(_ name: String) -> String? {
            uniqueId(name, in: visible, named: \.name)
        }
        func cents(_ token: Substring) -> Int? {
            guard let value = AmountParser.parse(String(token)), let amount = Transaction.cents(fromDollars: value), amount > 0 else { return nil }
            return amount
        }

        var input = clean(text)
        // Bound work on Shortcuts input and the sum of split amounts.
        if input.count > 2000 {
            return TransactionPrefill(accountId: nil, payee: "", amountCents: nil, budgetId: budgetId, date: now)
        }
        var date = now
        if let relative = input.firstMatch(of: /(?i)\b(?:on\s+)?(yesterday|today|tomorrow)\b/) {
            let days = ["yesterday": -1, "tomorrow": 1][relative.1.lowercased()] ?? 0
            date = Calendar.current.date(byAdding: .day, value: days, to: now) ?? now
            input.removeSubrange(relative.range)
        } else if let iso = input.firstMatch(of: /(?i)\b(?:on\s+)?(\d{4})-(\d{2})-(\d{2})\b/),
                  let day = Int("\(iso.1)\(iso.2)\(iso.3)") {
            let candidate = Transaction.date(fromYYYYMMDD: day)
            if Transaction.yyyymmdd(from: candidate) == day {
                date = candidate
            }
            input.removeSubrange(iso.range)
        } else if let match = dateMatch(in: input),
                  let detected = match.date, let range = Range(match.range, in: input),
                  input[range].contains(where: { $0.isLetter || $0 == "/" || $0 == "-" }) {
            date = detected
            input.removeSubrange(range)
        }
        input = clean(input).replacing(/(?i)\s+on$/, with: "")
        let income = input.contains(/(?i)\b(?:received|credited|refund|income)\b/)
        var accountId: String?
        if let account = input.matches(of: /(?i)\b(?:using|with|from|on|into)\s+(.+?)(?=\s+(?:at|for|split|using|with|into|category)\b|$)/).last,
           !(income && account.0.lowercased().hasPrefix("from ")) {
            accountId = uniqueId(clean(account.1), in: accounts.filter { !$0.closed }, named: \.name)
            input.removeSubrange(account.range)
        }

        var lines: [BudgetStore.SplitLineForm] = []
        var categoryId: String?
        var splitTotal: Int? = 0
        if let split = input.firstMatch(of: /(?i)\bsplit\b\s*(?:into|between)?\s*:?\s*/) {
            let parts = input[split.range.upperBound...].split(separator: /(?i)\s+and\s+|[,;]\s+/, omittingEmptySubsequences: false)
            for part in parts {
                let amount = part.firstMatch(of: /^\s*[\p{Sc}]?\s*(\d+(?:[.,]\d+)*)\s*(?i:for\s+)?/)
                let name = clean(part[(amount?.range.upperBound ?? part.startIndex)...])
                let value = amount.flatMap { cents($0.1) }
                if let sum = splitTotal, let value {
                    splitTotal = sum + value
                } else {
                    splitTotal = nil
                }
                lines.append(.init(categoryId: category(name), amount: value.map(SplitEntryMath.amountString) ?? ""))
            }
            if lines.count < 2 {
                lines.append(.init())
                splitTotal = nil
            }
            input = clean(input[..<split.range.lowerBound])
        }
        if let clause = input.firstMatch(of: /(?i)\b(?:for|category|in)\s+(.+?)(?=\s+at\b|$)/) {
            if lines.isEmpty {
                categoryId = category(clean(clause.1))
            }
            input.removeSubrange(clause.range)
        }
        input = clean(input)
        let amount = input.firstMatch(of: /(?:^|\s)\p{Sc}?\s*(\d+(?:[.,]\d+)*)(?=\s|$)/)
        let total = amount.flatMap { cents($0.1) } ?? (amount == nil && lines.count >= 2 ? splitTotal : nil)
        if let amount {
            input.removeSubrange(amount.range)
        }
        let payee = clean(input).replacing(/(?i)^(?:(?:i|spent|paid|received|refund|income|at|to|from|of)\b\s*)+/, with: "")
        var draft = TransactionPrefill(accountId: accountId, payee: payee,
                                       amountCents: total, budgetId: budgetId, date: date, categoryId: categoryId, isIncome: income)
        draft.splitLines = lines
        return draft
    }
}
