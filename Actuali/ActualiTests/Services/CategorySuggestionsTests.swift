import Testing
@testable import Actuali

struct CategorySuggestionsTests {
    private func row(_ id: String, _ category: String? = nil, _ notes: String? = nil) -> Transaction {
        Transaction(
            id: id, accountId: "checking", date: 20_260_412, amount: -500,
            payeeId: "shop", payeeName: "Market", categoryId: category, notes: notes,
            cleared: false, reconciled: false, isParent: false, tombstone: false
        )
    }

    private func suggestion(_ target: Transaction, history: [Transaction], actions: [Rule.Action] = []) async -> String? {
        let categories = ["food", "home", "hidden"].map {
            Category(id: $0, name: $0, groupId: "g", isIncome: false, hidden: $0 == "hidden", sortOrder: 0)
        }
        let group = CategoryGroup(id: "g", name: "Expenses", isIncome: false, hidden: false, sortOrder: 0, categories: categories)
        let rule = Rule(id: "r", stage: .default, conditionsOp: .and,
                        conditions: [.init(op: "is", field: "payee", value: .string("shop"))], actions: actions)
        let matches = await CategorySuggestions.suggest(
            for: [target], history: history, groups: [group], accountIds: ["checking"],
            rules: actions.isEmpty ? [] : [rule], context: .empty
        )
        return matches[target.id]?.id
    }

    @Test func normalizedMerchantRequiresRepeatedAgreement() async {
        var target = row("new")
        target.payeeName = nil
        target.importedPayee = "SQ *MARKET #123"
        let history = [row("1", "food"), row("2", "food")]
        #expect(await suggestion(target, history: [history[0]]) == nil)
        #expect(await suggestion(target, history: history) == "food")
        #expect(await suggestion(target, history: history + [row("3", "home")]) == nil)
        target.amount = 500
        #expect(await suggestion(target, history: history) == nil)
    }

    @Test func notesResolveMixedMerchantOnlyWithConsistentExamples() async {
        let target = row("new", nil, " PAINT ")
        let history = [row("1", "food"), row("2", "home", "paint"), row("3", "home", "Paint")]
        #expect(await suggestion(target, history: history) == "home")
        #expect(await suggestion(target, history: history + [row("4", "food", "paint")]) == nil)
        #expect(await suggestion(row("other"), history: history) == nil)
    }

    @Test func rulesWinIncludingExplicitClearAndDeletion() async {
        let history = [row("1", "food"), row("2", "food")]
        let set = Rule.Action(op: "set", field: "category", value: .string("home"))
        let clear = Rule.Action(op: "set", field: "category", value: .null)
        let delete = Rule.Action(op: "delete-transaction", value: .null)
        #expect(await suggestion(row("new"), history: history, actions: [set]) == "home")
        #expect(await suggestion(row("new"), history: history, actions: [clear]) == nil)
        #expect(await suggestion(row("new"), history: history, actions: [set, delete]) == nil)
    }

    @Test func skippedCategoryActionsLeaveHistoryAvailable() async {
        let history = [row("1", "food"), row("2", "food")]
        let options: [[String: RuleValue]] = [["splitIndex": .number(1)], ["template": .string("x")], ["formula": .string("x")]]
        for option in options {
            let skipped = Rule.Action(op: "set", field: "category", value: .string("home"), options: option)
            #expect(await suggestion(row("new"), history: history, actions: [skipped]) == "food")
        }
    }

    @Test func splitLinesNeedTwoDistinctPurchases() async {
        var first = row("a", "food")
        first.parentId = "receipt1"
        var second = row("b", "food")
        second.parentId = "receipt1"
        var target = row("new")
        target.parentId = "receipt3"
        #expect(await suggestion(target, history: [first, second]) == nil)
        second.parentId = "receipt2"
        #expect(await suggestion(target, history: [first, second]) == "food")
        #expect(await suggestion(row("unsplit"), history: [first, second]) == "food")
        second.categoryId = "home"
        #expect(await suggestion(target, history: [first, second]) == nil)
    }

    @Test func excludesIneligibleHistoryAndTargets() async {
        var outside = row("2", "food")
        outside.accountId = "outside"
        var transfer = row("3", "food")
        transfer.transferId = "paired"
        var parent = row("4", "food")
        parent.isParent = true
        let history = [row("1", "food"), row("5", "food")]
        #expect(await suggestion(row("new"), history: [history[0], outside, transfer, parent]) == nil)
        #expect(await suggestion(row("new"), history: [row("1", "hidden"), row("2", "hidden")]) == nil)
        #expect(await suggestion(row("new", "home"), history: history) == nil)
        transfer.categoryId = nil
        #expect(await suggestion(transfer, history: history) == nil)
    }
}
