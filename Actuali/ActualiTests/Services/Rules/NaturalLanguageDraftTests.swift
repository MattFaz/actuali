import Testing
@testable import Actuali

struct NaturalLanguageDraftTests {
    @Test func exceptionsApplyTogether() throws {
        let rule = try #require(NaturalLanguageDraft.rule(
            "Categorise Uber as travel, except when notes contain work unless account is Corporate.",
            categories: [("travel-id", "Travel")], accounts: [("card", "Corporate")]
        ))
        var transaction = Transaction(
            id: "tx", accountId: "personal", date: 20_260_503, amount: -500,
            payeeId: nil, payeeName: nil, categoryId: nil, categoryName: nil, notes: nil,
            cleared: false, reconciled: false, transferId: nil, isParent: false, parentId: nil,
            tombstone: false, sortOrder: nil, importedPayee: "UBER TRIP"
        )
        #expect(RulesEngine.apply(transaction, rules: [rule]).transaction.categoryId == "travel-id")
        transaction.notes = "Work trip"
        #expect(RulesEngine.apply(transaction, rules: [rule]).changedFields.isEmpty)
        transaction.notes = nil
        transaction.accountId = "card"
        #expect(RulesEngine.apply(transaction, rules: [rule]).changedFields.isEmpty)
    }

    @Test func smartApostrophesInRuleDrafts() throws {
        let request = "Categorize Trader Joe’s as Sam’s Food unless account is Joe's Card"
        let accounts = [(id: "card", name: "Joe’s Card")]
        let rule = try #require(NaturalLanguageDraft.rule(request, categories: [("food", "Sam's Food")], accounts: accounts))
        #expect(rule.conditions.first?.value == .string("Trader Joe's"))
        #expect(rule.conditions.last?.value == .string("card"))
        #expect(rule.actions.first?.value == .string("food"))
        #expect(NaturalLanguageDraft.rule(request, categories: [("a", "Sam's Food"), ("b", "Sam’s Food")], accounts: accounts) == nil)
    }

    @Test func importedPayeeException() throws {
        let rule = try #require(NaturalLanguageDraft.rule(
            "If imported payee contains Uber then set category to Travel unless imported payee contains Eats",
            categories: [("travel", "Travel")], accounts: []
        ))
        #expect(rule.conditions.last == Rule.Condition(op: "doesNotContain", field: "imported_payee", value: .string("Eats"), options: nil))
    }

    @Test func unresolvedOrUnsupportedRequestsFailClosed() {
        for text in ["Categorize Uber as Unknown", "Categorize Uber as Travel except weekends",
                     "Categorize Uber as Travel unless account is Missing",
                     "Categorize Uber as Travel except notes contain work or lunch"] {
            #expect(NaturalLanguageDraft.rule(text, categories: [("a", "Travel")], accounts: []) == nil)
        }
        #expect(NaturalLanguageDraft.rule("Categorize Uber as Travel", categories: [("a", "Travel"), ("b", "travel")], accounts: []) == nil)
    }

    @Test func contributionDrafts() throws {
        let fixed = try #require(NaturalLanguageDraft.automation("Set aside $25.50 each week"))
        #expect(fixed.template.amount == 25.5)
        #expect(fixed.template.period?.period == .week)
        let share = try #require(NaturalLanguageDraft.automation("Budget 12,5% of last month's income"))
        #expect(share.template.percent == 12.5)
        #expect(share.template.previous == true)
        #expect(NaturalLanguageDraft.automation("Budget 12,5% of last month’s income")?.template.previous == true)
        #expect(share.template.category == "all income")
        for text in ["Add 10 monthly except December", "Add -2 daily", "Budget 101% of income", "Budget $0 monthly", "Add 1,000 monthly"] {
            #expect(NaturalLanguageDraft.automation(text) == nil)
        }
    }
}
