import Foundation

/// Local, whole-sentence matches only. Never discard a qualifier to get a draft.
enum NaturalLanguageDraft {
    typealias Choice = (id: String, name: String)

    private static func uniqueID(_ name: Substring, in choices: [Choice]) -> String? {
        let wanted = String(name)
        let matches = choices.filter {
            $0.name.replacingOccurrences(of: "’", with: "'").caseInsensitiveCompare(wanted) == .orderedSame
        }
        return matches.count == 1 ? matches.first?.id : nil
    }

    private static func sentence(_ input: String) -> String {
        // The iOS keyboard inserts smart apostrophes in names and “last month’s income”.
        var text = input.replacingOccurrences(of: "’", with: "'")
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        if text.last == "." {
            text.removeLast()
        }
        return text
    }

    static func rule(_ input: String, categories: [Choice], accounts: [Choice]) -> Rule? {
        let text = sentence(input)
        let parts = text.split(separator: #/(?i),? (?:except(?: when| if)?|unless) /#, omittingEmptySubsequences: false)
        guard let request = parts.first,
              let match = request.wholeMatch(of: #/(?i)(?:categori[sz]e (.+?) as |(?:if|when) imported payee contains (.+?),? (?:then )?set category to )(.+)/#),
              let merchant = match.1 ?? match.2,
              merchant.firstMatch(of: #/(?i)\b(?:except|unless|and|or|if|when|but)\b/#) == nil,
              let category = uniqueID(match.3, in: categories) else { return nil }

        var draft = Rule.empty()
        draft.conditions = [.init(op: "contains", field: "imported_payee", value: .string(String(merchant)), options: nil)]
        for exception in parts.dropFirst() {
            if let account = exception.wholeMatch(of: #/(?i)(?:the )?account is (.+)/#),
               let id = uniqueID(account.1, in: accounts) {
                draft.conditions.append(.init(op: "isNot", field: "account", value: .string(id), options: nil))
            } else if let exclusion = exception.wholeMatch(of: #/(?i)(notes|imported payee) contains? (.+)/#),
                      exclusion.2.firstMatch(of: #/(?i)\b(?:and|or|except|unless|if|when|but)\b/#) == nil {
                let field = exclusion.1.lowercased() == "notes" ? "notes" : "imported_payee"
                draft.conditions.append(.init(op: "doesNotContain", field: field, value: .string(String(exclusion.2)), options: nil))
            } else {
                return nil
            }
        }
        draft.actions = [.init(op: "set", field: "category", value: .string(category), options: nil)]
        return draft
    }

    static func automation(_ input: String, currentMonth: String = BudgetMonthMath.currentMonth()) -> AutomationEntry? {
        let text = sentence(input).lowercased()
        if let match = text.wholeMatch(of: #/(?:budget|allocate|add|set aside) ([0-9]{1,3}(?:[.,][0-9]{1,2})?)% of (last month's |this month's |all )?income/#),
           let percent = AmountParser.parse(String(match.1)), percent > 0, percent <= 100 {
            var template = BudgetAutomations.defaultTemplate(for: .percentage)
            template.percent = percent
            template.previous = match.2 == "last month's "
            return AutomationEntry(template: template, displayType: .percentage)
        }

        guard let match = text.wholeMatch(of: #/(?:budget|allocate|add|set aside) \$?([0-9]{1,9}(?:[.,][0-9]{1,2})?) (?:every |each |a |per )?(day|daily|week|weekly|month|monthly|year|yearly)/#),
              let amount = AmountParser.parse(String(match.1)), amount > 0 else { return nil }
        var template = BudgetAutomations.defaultTemplate(for: .fixed, currentMonth: currentMonth)
        template.amount = amount
        switch match.2 {
        case "day", "daily": template.period?.period = .day
        case "week", "weekly": template.period?.period = .week
        case "year", "yearly": template.period?.period = .year
        default: template.period?.period = .month
        }
        return AutomationEntry(template: template, displayType: .fixed)
    }
}
