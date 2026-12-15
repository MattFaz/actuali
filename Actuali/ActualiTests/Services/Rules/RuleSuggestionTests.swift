import Foundation
import Testing
@testable import Actuali

struct RuleSuggestionTests {
    private let rows = (1...3).map {
        Transaction(id: String($0), accountId: "a", date: 20_261_200 + $0, amount: -500,
                    payeeId: "shop", payeeName: "Market", categoryId: "food", categoryName: "Food", cleared: true, reconciled: false,
                    isParent: false, tombstone: false)
    }

    private func edit(_ rows: [Transaction]) -> HistoryAction {
        let before = rows.map { row in
            var old = row
            old.categoryId = "other"
            return old
        }
        return HistoryAction(id: "edit", createdAt: Date(), budgetID: "budget", kind: .edited,
                             before: before, after: rows, status: .applied)
    }

    @Test func reviewableDraft() throws {
        let edits = RuleSuggestion.corrections(in: [edit(rows)])
        let suggestions = RuleSuggestion.candidates(edits: edits, live: rows, rules: [])
        #expect(suggestions.count == 1)
        let suggestion = try #require(suggestions.first)
        #expect(suggestion.examples == rows)
        #expect(suggestion.pair == .init(payee: "Market", category: "Food"))
        var opening = rows
        opening[0].startingBalanceFlag = true
        #expect(RuleSuggestion.candidates(edits: edits, live: opening, rules: []).isEmpty)
        var incoming = rows[0]
        incoming.categoryId = nil
        let draft = suggestion.draft()
        #expect(RulesEngine.apply(incoming, rules: [draft]).transaction.categoryId == "food")
        incoming.payeeId = "elsewhere"
        #expect(RulesEngine.apply(incoming, rules: [draft]).transaction.categoryId == nil)
        #expect(RuleSuggestion.candidates(edits: edits, live: rows, rules: [draft]).isEmpty)
        var broader = draft
        broader.conditions = [.init(op: "oneOf", field: "payee", value: .list([.string("shop"), .string("other")]))]
        #expect(RuleSuggestion.candidates(edits: edits, live: rows, rules: [broader]).isEmpty)
        broader.tombstone = true
        #expect(RuleSuggestion.candidates(edits: edits, live: rows, rules: [broader]).count == 1)
    }

    @Test func requiresDistinctLiveConsistentCorrections() {
        var undone = edit(rows)
        undone.status = .undone
        let repeated = edit([rows[0]])
        #expect(RuleSuggestion.corrections(in: [undone, repeated, repeated]).count == 1)
        let edits = RuleSuggestion.corrections(in: [edit(rows)])
        #expect(RuleSuggestion.candidates(edits: edits, live: Array(rows.dropLast()), rules: []).isEmpty)
        var changed = rows
        changed[0].categoryId = "fuel"
        let mixed = RuleSuggestion.corrections(in: [edit(changed), edit(rows)])
        #expect(RuleSuggestion.candidates(edits: mixed, live: changed, rules: []).isEmpty)
        #expect(RuleSuggestion.candidates(edits: edits, live: changed, rules: []).isEmpty)
        changed = rows
        changed[0].transferId = "peer"
        #expect(RuleSuggestion.candidates(edits: edits, live: changed, rules: []).isEmpty)
    }
}
