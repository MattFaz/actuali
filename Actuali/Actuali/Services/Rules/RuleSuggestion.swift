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
        var rule = Rule.empty()
        rule.conditions = [.init(op: "is", field: "payee", value: .string(id))]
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

    static func candidates(edits: [String: Transaction], live: [Transaction], rules: [Rule]) -> [RuleSuggestion] {
        let rows = live.filter {
            $0.payeeId != nil && $0.payeeId == edits[$0.id]?.payeeId &&
                !$0.tombstone && !$0.startingBalanceFlag && !$0.isParent && $0.parentId == nil &&
                $0.transferId == nil && $0.transferAcct == nil && $0.schedule == nil
        }
        let categoryRules = rules.filter { !$0.tombstone && $0.actions.contains { $0.field == "category" } }
        return Dictionary(grouping: rows, by: \.payeeId).compactMap { payee, group -> RuleSuggestion? in
            guard let payee, !payee.isEmpty, group.count >= 3, let category = group.first?.categoryId,
                  group.allSatisfy({ $0.categoryId == category && edits[$0.id]?.categoryId == category }) else { return nil }
            // A broader rule (including an OR or payee list) can already cover these examples.
            for row in group {
                var incoming = row
                incoming.categoryId = nil
                let bag = TransactionBag(incoming)
                if categoryRules.contains(where: { RulesEngine.evalConditions($0, bag: bag) }) {
                    return nil
                }
            }
            return RuleSuggestion(id: payee, categoryId: category, examples: Array(group.prefix(3)))
        }.sorted { $0.id < $1.id }
    }
}
