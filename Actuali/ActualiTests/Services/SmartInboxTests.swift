import Foundation
import Testing
@testable import Actuali

struct SmartInboxTests {
    let payee = Payee(id: "shop", name: "Shop")
    let category = Category(id: "food", name: "Food", groupId: "g", isIncome: false, hidden: false, sortOrder: 0)

    func purchase(_ day: Int, amount: Int = -500) -> Transaction {
        Transaction(id: "t\(day)", accountId: "a", date: 20_260_100 + day, amount: amount,
                    payeeId: payee.id, payeeName: payee.name, categoryId: category.id,
                    categoryName: category.name, cleared: true, reconciled: false,
                    isParent: false, tombstone: false, schedule: "monthly")
    }

    func suggestions(_ rows: [Transaction], rules: [Rule]? = []) -> [SmartInboxItem] {
        SmartInboxItem.suggestions(transactions: rows, payees: [payee], categories: [category], rules: rules)
    }

    @Test @MainActor func consistentHistoryProposesEditableRuleAndCategory() throws {
        var missing = purchase(4)
        missing.categoryId = nil
        let rows = [purchase(1), missing, purchase(3), purchase(2)]
        let items = suggestions(rows)
        #expect(items.map(\.suggestion) == [.category(category), .rule(category)])
        let draft = try #require(items.last?.ruleDraft)
        try BudgetStore.validate(draft)
        #expect(draft.conditions.first?.value == .string(payee.id))
        #expect(draft.actions.first?.value == .string(category.id))
        #expect(suggestions(rows, rules: [draft]) == suggestions(rows, rules: nil))
        var schedule = draft
        schedule.conditions.append(.init(op: "is", field: "date", value: .string("2030-01-01")))
        schedule.actions.append(.init(op: "link-schedule", field: nil, value: .string("monthly")))
        #expect(suggestions(rows, rules: [schedule]) == suggestions(rows, rules: nil))
        var broader = draft
        broader.conditions = [.init(op: "oneOf", field: "payee", value: .list([.string(payee.id), .string("other")]))]
        #expect(suggestions(rows, rules: [broader]) == suggestions(rows, rules: nil))
        broader.tombstone = true
        #expect(suggestions(rows, rules: [broader]) == items)
        var different = purchase(5)
        different.categoryId = "other"
        #expect(suggestions(rows + [different]).isEmpty)
        #expect(missing.categoryId == nil)
    }

    @Test func matchesOnlyUnambiguousImportedNames() {
        var row = purchase(1)
        row.payeeId = nil
        row.payeeName = nil
        row.importedPayee = "SQ *SHOP #42"
        #expect(suggestions([row]).map(\.suggestion) == [.payee(payee)])
        row.payeeId = "raw"
        row.payeeName = row.importedPayee
        #expect(suggestions([row]).map(\.suggestion) == [.payee(payee)])
        row.payeeName = "Custom name"
        #expect(suggestions([row]).isEmpty)
        row.payeeId = nil
        let transfer = Payee(id: "transfer", name: "SHOP", transferAccountId: "other")
        #expect(SmartInboxItem.suggestions(transactions: [row], payees: [payee, transfer], categories: [], rules: []).isEmpty)
        let second = Payee(id: "two", name: "SHOP")
        #expect(SmartInboxItem.suggestions(transactions: [row], payees: [payee, second], categories: [], rules: []).isEmpty)
    }

    @Test func duplicatesRequireSameAccountAndDoNotCountAsHistory() {
        var other = purchase(2)
        other.date = purchase(1).date
        let rows = [purchase(1), other]
        #expect(suggestions(rows).map(\.suggestion) == [.duplicate(other)])
        #expect(suggestions(rows) == suggestions(rows.reversed()))
        other.accountId = "b"
        #expect(suggestions([purchase(1), other]).isEmpty)
        other.accountId = "a"
        other.reconciled = true
        #expect(suggestions([purchase(1), other]).isEmpty)
    }

    @Test func unequalDuplicatesStayReviewOnly() {
        let manual = purchase(1)
        var imported = purchase(2, amount: -550)
        let item = SmartInboxItem(transaction: manual, suggestion: .duplicate(imported))
        #expect(item.mergeCandidate == nil)
        imported.amount = manual.amount
        #expect(SmartInboxItem(transaction: manual, suggestion: .duplicate(imported)).mergeCandidate == imported)
    }

    @Test func preservesDetectorRuleConditions() {
        var draft = Rule.empty()
        draft.conditions = [.init(op: "contains", field: "imported_payee", value: .string("Shop"), options: nil)]
        draft.actions = [.init(op: "set", field: "category", value: .string(category.id), options: nil)]
        let item = SmartInboxItem(transaction: purchase(1), suggestion: .rule(category), suggestedRule: draft)
        #expect(item.ruleDraft == draft)
    }

    @Test func dismissalsAreStableAndBudgetScoped() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let rows = [purchase(1), purchase(2), purchase(3)]
        let item = try #require(suggestions(rows).first)
        item.dismiss(in: "a", defaults: defaults)
        let next = try #require(suggestions(rows + [purchase(4)]).first)
        #expect(SmartInboxItem.dismissed(in: "a", defaults: defaults) == [next.id])
        #expect(SmartInboxItem.dismissed(in: "b", defaults: defaults).isEmpty)
    }

    @Test func priceRiseNeedsStableScheduledPayments() {
        let first = purchase(1), second = purchase(2)
        var higher = purchase(3, amount: -600)
        #expect(suggestions([second, higher, first], rules: nil).map(\.suggestion) == [.priceRise(second)])
        higher.schedule = nil
        #expect(suggestions([first, second, higher], rules: nil).isEmpty)
        higher.schedule = "monthly"
        higher.transferId = "transfer"
        #expect(suggestions([first, second, higher]).isEmpty)
    }
}
