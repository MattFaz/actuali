import Foundation

struct RuleSuggestion: Identifiable {
    let id: String // payee ID
    let categoryId: String
    let examples: [Transaction]

    var pair: RuleSuggestionAI.Pair? {
        guard let row = examples.first, let payee = row.payeeName, let category = row.categoryName else { return nil }
        return .init(payee: payee, category: category)
    }

    func draft() -> Rule {
        Self.draft(payee: id, categoryId: categoryId)
    }

    var dismissalId: String {
        Self.dismissalId(payee: id, categoryId: categoryId)
    }

    static func dismissalId(payee: String, categoryId: String) -> String {
        "rule:\(payee):\(categoryId)"
    }

    static func draft(payee: String, categoryId: String) -> Rule {
        var rule = Rule.empty()
        rule.conditions = [.init(op: "is", field: "payee", value: .string(payee))]
        rule.actions = [.init(op: "set", field: "category", value: .string(categoryId))]
        return rule
    }

    /// History is newest first. Editing one row repeatedly is only one example.
    static func corrections(in actions: [HistoryAction]) -> [String: Transaction] {
        var edits: [String: Transaction] = [:]
        for action in actions where action.status == .applied && action.kind == .edited {
            let before = Dictionary(action.before.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            for row in action.after where edits[row.id] == nil {
                guard let old = before[row.id], old.categoryId != row.categoryId,
                      old.payeeId == row.payeeId, old.transferId == nil, !old.isParent, old.parentId == nil else { continue }
                edits[row.id] = row
            }
        }
        return edits
    }

    static func candidates(
        edits: [String: Transaction], live: [Transaction], rules: [Rule], context: RuleContext = .empty
    ) -> [RuleSuggestion] {
        let rows = live.filter {
            !$0.tombstone && !$0.startingBalanceFlag && !$0.isParent &&
                $0.transferId == nil && $0.transferAcct == nil
        }
        let categoryRules = categoryRules(in: rules)
        return Dictionary(grouping: rows, by: \.payeeId).compactMap { payee, history -> RuleSuggestion? in
            // Split lines can contradict a category but never count as corrections.
            let group = history.filter { $0.parentId == nil && $0.schedule == nil && edits[$0.id]?.payeeId == $0.payeeId }
            guard let payee, !payee.isEmpty, group.count >= 3, let category = group.first?.categoryId,
                  group.allSatisfy({ $0.categoryId == category && edits[$0.id]?.categoryId == category }),
                  history.allSatisfy({ $0.categoryId == nil || $0.categoryId == category }),
                  !isCovered(group, by: categoryRules, context: context) else { return nil }
            return RuleSuggestion(id: payee, categoryId: category, examples: Array(group.prefix(3)))
        }.sorted { $0.id < $1.id }
    }

    static func categoryRules(in rules: [Rule]) -> [Rule] {
        rules.filter { !$0.tombstone && $0.actions.contains { $0.field == "category" } }
    }

    static func isCovered(_ examples: [Transaction], by categoryRules: [Rule], context: RuleContext) -> Bool {
        guard !categoryRules.isEmpty, let payee = examples.first?.payeeId else { return false }
        // A schedule targets the next occurrence, so past rows can miss its date.
        if categoryRules.contains(where: { rule in
            rule.conditions.contains { $0.field == "payee" && $0.op == "is" && $0.value == .string(payee) }
        }) {
            return true
        }
        return examples.contains { row in
            var incoming = row
            incoming.categoryId = nil
            let bag = TransactionBag(incoming, context: context)
            return categoryRules.contains { RulesEngine.evalConditions($0, bag: bag) }
        }
    }
}
