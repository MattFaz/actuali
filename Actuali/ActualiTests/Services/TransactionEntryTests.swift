import Foundation
import Testing
@testable import Actuali

struct TransactionEntryTests {
    let account = Account(id: "a", name: "Everyday Card", type: .checking, offBudget: false, closed: false, sortOrder: 0, balance: 0)
    let categories = ["Food", "Home"].map {
        Category(id: $0, name: $0, groupId: "g", isIncome: false, hidden: false, sortOrder: 0)
    }

    @Test func merchantBeforePrefixMatches() {
        var payees = (1...40).map { Payee(id: String($0), name: "Food Shop \($0)") }
        payees.append(Payee(id: "whole", name: "Whole Foods"))
        payees.append(Payee(id: "closed", name: "Whole", tombstone: true))
        payees.append(Payee(id: "transfer", name: "Foods", transferAccountId: "checking"))
        let names = BudgetStore.entryPayees(payees, for: "40 at Whole Foods")
        #expect(names.count == 30)
        #expect(names.first == "Whole Foods")
        #expect(!names.contains("Whole"))
        #expect(!names.contains("Foods"))
    }

    @Test func uniquePartialNames() {
        let payees = [Payee(id: "p", name: "Whole Foods")]
        let draft = TransactionTextParser.draft("10 at Whole for Foo using Card", accounts: [account], categories: categories, payees: payees)
        #expect(draft.accountId == "a")
        #expect(draft.payee == "Whole Foods")
        #expect(draft.categoryId == "Food")
        let ambiguous = TransactionTextParser.draft("10 at Whole for Foo using Card", accounts: [account, account], categories: categories + categories, payees: payees + payees)
        #expect(ambiguous.accountId == nil)
        #expect(ambiguous.categoryId == nil)
        #expect(ambiguous.payee == "Whole")
    }

    @Test func purchase() {
        let now = Date()
        let draft = TransactionTextParser.draft("I spent $12.50 at Café Blue for food using everyday card yesterday.", accounts: [account], categories: categories, budgetId: "budget", now: now)
        #expect(draft.budgetId == "budget")
        #expect(draft.accountId == "a")
        #expect(draft.amountCents == 1250)
        #expect(draft.payee == "Café Blue")
        #expect(draft.categoryId == "Food")
        #expect(!draft.isIncome)
        #expect(Calendar.current.isDateInYesterday(draft.date))
    }

    @Test func income() {
        let draft = TransactionTextParser.draft("Received 25,50 from Alex into Everyday Card", accounts: [account], categories: categories)
        #expect(draft.isIncome)
        #expect(draft.payee == "Alex")
        #expect(draft.amountCents == 2550)
        #expect(draft.accountId == "a")
    }

    @Test func split() {
        let draft = TransactionTextParser.draft("At Market split $10.25 for Food and 5 Home using Everyday Card", accounts: [account], categories: categories)
        #expect(draft.payee == "Market")
        #expect(draft.accountId == "a")
        #expect(draft.amountCents == 1525)
        #expect(draft.splitLines.map(\.amount) == ["10.25", "5.00"])
        #expect(draft.splitLines.map(\.categoryId) == ["Food", "Home"])
        #expect(draft.categoryId == nil)
    }

    @Test func exampleInForm() {
        var visa = account
        visa.name = "Visa"
        let draft = TransactionTextParser.draft("30 at Market using Visa yesterday split 20 Food and 10 Home", accounts: [visa], categories: categories)
        #expect(draft.accountId == visa.id)
        #expect(draft.payee == "Market")
        #expect(draft.amountCents == 3000)
        #expect(draft.splitLines.map(\.categoryId) == ["Food", "Home"])
        #expect(Calendar.current.isDateInYesterday(draft.date))
    }

    @Test func explicitDay() {
        let draft = TransactionTextParser.draft("Paid $7 at 7-Eleven on 2026-07-12", accounts: [], categories: [])
        #expect(Transaction.yyyymmdd(from: draft.date) == 20_260_712)
        #expect(draft.amountCents == 700)
        #expect(draft.payee == "7-Eleven")
    }

    @Test func incompleteSplitPreservesMismatch() {
        let draft = TransactionTextParser.draft("$20 at Market split 10 Food and Home", accounts: [], categories: categories)
        #expect(draft.amountCents == 2000)
        #expect(draft.splitLines.map(\.amount) == ["10.00", ""])
    }

    @Test func ambiguousOrUnavailable() {
        var closed = account
        closed.closed = true
        let draft = TransactionTextParser.draft("7-Eleven for Food using Everyday Card", accounts: [closed], categories: categories + categories)
        #expect(draft.amountCents == nil)
        #expect(draft.accountId == nil)
        #expect(draft.categoryId == nil)
    }
}
