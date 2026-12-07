import Foundation
import Testing
@testable import Actuali

struct ReceiptImportTests {
    private func item(_ name: String, _ cents: Int, _ categoryId: String?) -> ReceiptItem {
        ReceiptItem(name: name, amountCents: cents, categoryId: categoryId)
    }

    private func order(total: Int, date: Int? = 20_261_205, items: [ReceiptItem] = []) -> ReceiptOrder {
        ReceiptOrder(payee: "Amazon", date: date, totalCents: total, items: items)
    }

    private func transaction(
        _ id: String, amount: Int = -4218, date: Int = 20_261_207, categoryId: String? = nil,
        reconciled: Bool = false, isParent: Bool = false, parentId: String? = nil, transferId: String? = nil
    ) -> Transaction {
        Transaction(
            id: id, accountId: "acct-1", date: date, amount: amount,
            payeeId: "payee-1", payeeName: "AMZN Mktp", categoryId: categoryId, categoryName: nil,
            notes: "card 1234", cleared: true, reconciled: reconciled, transferId: transferId,
            isParent: isParent, parentId: parentId, tombstone: false, sortOrder: 100
        )
    }

    // MARK: lines

    /// Items list pre-tax prices; the split has to add up to what was charged,
    /// so tax and shipping are shared out in proportion.
    @Test func taxAndShippingAreSharedOutInProportion() {
        let lines = ReceiptImport.lines(for: order(total: 11000, items: [
            item("Olive oil", 6000, "food"),
            item("Dish soap", 4000, "home"),
        ]))

        #expect(lines == [
            ReceiptCategoryLine(categoryId: "food", amountCents: 6600, itemNames: ["Olive oil"]),
            ReceiptCategoryLine(categoryId: "home", amountCents: 4400, itemNames: ["Dish soap"]),
        ])
    }

    @Test func itemsInTheSameCategoryBecomeOneLine() {
        let lines = ReceiptImport.lines(for: order(total: 3000, items: [
            item("Rice", 1000, "food"),
            item("Soap", 1000, "home"),
            item("Beans", 1000, "food"),
        ]))

        #expect(lines == [
            ReceiptCategoryLine(categoryId: "food", amountCents: 2000, itemNames: ["Rice", "Beans"]),
            ReceiptCategoryLine(categoryId: "home", amountCents: 1000, itemNames: ["Soap"]),
        ])
    }

    /// A split is rejected unless its lines add up exactly, so rounding must
    /// never lose or invent a cent.
    @Test(arguments: [100, 101, 1000, 4218, 9999, 12345])
    func linesAlwaysAddUpToTheTotal(_ total: Int) {
        let lines = ReceiptImport.lines(for: order(total: total, items: [
            item("A", 333, "a"), item("B", 333, "b"), item("C", 334, nil),
        ]))

        #expect(lines.reduce(0) { $0 + $1.amountCents } == total)
        #expect(lines.allSatisfy { $0.amountCents >= 0 })
    }

    /// 10.00 over three equal items: the two spare cents go to the first lines.
    @Test func centsLostToRoundingGoToTheEarlierOfEqualLines() {
        let lines = ReceiptImport.lines(for: order(total: 1001, items: [
            item("A", 100, "a"), item("B", 100, "b"), item("C", 100, "c"),
        ]))

        #expect(lines.map(\.amountCents) == [334, 334, 333])
    }

    @Test func anOrderWithoutPricedItemsIsOneUncategorisedLine() {
        let lines = ReceiptImport.lines(for: order(total: 4218, items: [item("Mystery", 0, "food")]))

        #expect(lines == [ReceiptCategoryLine(categoryId: nil, amountCents: 4218, itemNames: ["Mystery"])])
    }

    @Test func mergedCombinesLinesTheUserGaveTheSameCategory() {
        let merged = ReceiptImport.merged([
            ReceiptCategoryLine(categoryId: "food", amountCents: 600, itemNames: ["Rice"]),
            ReceiptCategoryLine(categoryId: nil, amountCents: 100, itemNames: ["Bag"]),
            ReceiptCategoryLine(categoryId: "food", amountCents: 300, itemNames: ["Beans"]),
        ])

        #expect(merged == [
            ReceiptCategoryLine(categoryId: "food", amountCents: 900, itemNames: ["Rice", "Beans"]),
            ReceiptCategoryLine(categoryId: nil, amountCents: 100, itemNames: ["Bag"]),
        ])
    }

    // MARK: matching

    @Test func candidatesArePlainOutflowsOfExactlyTheTotalNearestFirst() {
        let found = ReceiptImport.candidates(for: order(total: 4218), among: [
            transaction("far", date: 20_261_220),
            transaction("near", date: 20_261_206),
            transaction("other-amount", amount: -4219),
            transaction("inflow", amount: 4218),
            transaction("categorised", date: 20_261_206, categoryId: "food"),
            transaction("reconciled", reconciled: true),
            transaction("split-parent", isParent: true),
            transaction("split-child", parentId: "split-parent"),
            transaction("transfer", transferId: "other-leg"),
        ])

        // A wrong category is fixable too, so categorised rows are offered;
        // on the same day the one still needing a category comes first.
        #expect(found.map(\.id) == ["near", "categorised", "far"])
    }

    @Test func undatedOrdersListCandidatesNewestFirst() {
        let found = ReceiptImport.candidates(for: order(total: 4218, date: nil), among: [
            transaction("older", date: 20_261_101),
            transaction("newer", date: 20_261_201),
        ])

        #expect(found.map(\.id) == ["newer", "older"])
    }

    /// The card is charged at shipping, so a few days after the order date is
    /// normal; months later is a different purchase of the same amount.
    @Test(arguments: [
        (20_261_203, "tx"), // two days early
        (20_261_205, "tx"),
        (20_261_226, "tx"), // three weeks later
        (20_261_202, nil),
        (20_261_227, nil),
        (20_270_301, nil),
    ] as [(Int, String?)])
    func bestMatchNeedsATransactionInsideTheWindow(_ transactionDate: Int, _ expected: String?) {
        let candidates = [transaction("tx", date: transactionDate)]

        #expect(ReceiptImport.bestMatch(for: order(total: 4218), among: candidates)?.id == expected)
    }

    /// Two purchases of the same amount a few days apart: the one already
    /// categorised has been dealt with, so the receipt is for the other.
    @Test func bestMatchPrefersATransactionStillNeedingACategory() {
        let candidates = ReceiptImport.candidates(for: order(total: 4218), among: [
            transaction("done", date: 20_261_205, categoryId: "food"),
            transaction("open", date: 20_261_209),
        ])

        #expect(ReceiptImport.bestMatch(for: order(total: 4218), among: candidates)?.id == "open")
    }

    @Test func bestMatchFallsBackToACategorisedTransactionSoItCanBeCorrected() {
        let candidates = [transaction("done", date: 20_261_206, categoryId: "food")]

        #expect(ReceiptImport.bestMatch(for: order(total: 4218), among: candidates)?.id == "done")
    }

    @Test func anUndatedOrderOnlyMatchesWhenThereIsNoChoiceToMake() {
        let undated = order(total: 4218, date: nil)

        #expect(ReceiptImport.bestMatch(for: undated, among: [transaction("only")])?.id == "only")
        #expect(ReceiptImport.bestMatch(for: undated, among: [transaction("a"), transaction("b")]) == nil)
        #expect(ReceiptImport.bestMatch(for: undated, among: []) == nil)
    }

    // MARK: review drafts

    @Test func aDraftPreselectsAConfidentMatchAndOtherwiseANewTransaction() {
        let matched = ReceiptDraft(order: order(total: 4218), transactions: [transaction("tx")])
        let unmatched = ReceiptDraft(order: order(total: 4218), transactions: [transaction("tx", amount: -1)])

        #expect(matched.target == .existing(transactionId: "tx"))
        #expect(matched.candidates.map(\.id) == ["tx"])
        #expect(unmatched.target == .new)
        #expect(unmatched.candidates.isEmpty)
    }

    /// Two orders of the same total aren't both preselected onto one charge.
    /// The second order takes the next charge or becomes a new transaction,
    /// and can still be pointed at the first charge by hand.
    @Test func aTransactionIsPreselectedForOnlyOneOrder() async {
        let near = transaction("near", date: 20_261_206)
        let far = transaction("far", date: 20_261_210)

        let twoCharges = await ReceiptImport.drafts(for: [order(total: 4218), order(total: 4218)]) { _ in [near, far] }
        let oneCharge = await ReceiptImport.drafts(for: [order(total: 4218), order(total: 4218)]) { _ in [near] }

        #expect(twoCharges.map(\.target) == [.existing(transactionId: "near"), .existing(transactionId: "far")])
        #expect(oneCharge.map(\.target) == [.existing(transactionId: "near"), .new])
        #expect(oneCharge[1].candidates.map(\.id) == ["near"])
    }

    /// A restaurant charge is pending at the amount before the tip, so an
    /// order with a tip matches either amount.
    @Test func anOrderWithATipAlsoMatchesTheChargeBeforeTheTip() {
        var tipped = order(total: 23798)
        tipped.tipCents = 3966
        let pending = transaction("pending", amount: -19832)
        let settled = transaction("settled", amount: -23798)
        let other = transaction("other", amount: -3966)

        #expect(tipped.chargeAmounts == [23798, 19832])
        #expect(Set(ReceiptImport.candidates(for: tipped, among: [pending, settled, other]).map(\.id))
            == ["pending", "settled"])
        #expect(order(total: 23798).chargeAmounts == [23798])
    }

    /// A split written onto a charge still pending without its tip has to add
    /// up to that charge, not to the receipt's total.
    @Test func linesAreFittedToTheMatchedTransactionsAmount() {
        let lines = [
            ReceiptCategoryLine(categoryId: "food", amountCents: 15000, itemNames: ["Dinner"]),
            ReceiptCategoryLine(categoryId: "drinks", amountCents: 8798, itemNames: ["Wine"]),
        ]

        let fitted = ReceiptImport.scaled(lines, to: 19832)

        #expect(fitted.map(\.amountCents).reduce(0, +) == 19832)
        #expect(fitted.map(\.categoryId) == ["food", "drinks"])
        #expect(fitted[0].amountCents == 12500)
    }

    /// A refund or a misread total has no charge to match or add.
    @Test func ordersWithoutAPositiveTotalAreLeftOut() async {
        let drafts = await ReceiptImport.drafts(for: [order(total: -1250), order(total: 0), order(total: 4218)]) { _ in [] }

        #expect(drafts.map(\.order.totalCents) == [4218])
    }

    /// The model is only offered categories the user could pick by hand, and
    /// the group name is what tells two "Other" categories apart.
    @Test func categoryOptionsAreVisibleExpenseCategoriesNamedWithTheirGroup() {
        func category(_ id: String, _ name: String, hidden: Bool = false) -> Actuali.Category {
            Actuali.Category(id: id, name: name, groupId: "g", isIncome: false, hidden: hidden, sortOrder: 0)
        }
        func group(_ name: String, isIncome: Bool = false, hidden: Bool = false, _ categories: [Actuali.Category]) -> CategoryGroup {
            CategoryGroup(id: name, name: name, isIncome: isIncome, hidden: hidden, sortOrder: 0, categories: categories)
        }

        let options = ReceiptImport.categoryOptions(from: [
            group("Everyday", [category("food", "Groceries"), category("old", "Retired", hidden: true)]),
            group("Income", isIncome: true, [category("pay", "Salary")]),
            group("Archive", hidden: true, [category("gone", "Gone")]),
            group("Home", [category("other", "Other")]),
        ])

        #expect(options == [
            ReceiptCategoryOption(id: "food", name: "Everyday: Groceries"),
            ReceiptCategoryOption(id: "other", name: "Home: Other"),
        ])
    }

    // MARK: forms

    @Test func aSingleCategoryOrderBecomesAPlainExpenseWithAnExplicitCategory() {
        let form = ReceiptImport.newTransactionForm(
            order: order(total: 4218),
            lines: [ReceiptCategoryLine(categoryId: "food", amountCents: 4218, itemNames: [])],
            accountId: "acct-1"
        )

        #expect(form.accountId == "acct-1")
        #expect(form.type == .expense)
        #expect(form.amount == "42.18")
        #expect(form.payeeName == "Amazon")
        #expect(Transaction.yyyymmdd(from: form.date) == 20_261_205)
        #expect(form.categoryId == "food")
        #expect(form.categoryIsExplicit)
        #expect(form.splits.isEmpty)
        #expect(!form.recordLocation)
    }

    @Test func anUndatedOrderIsAddedToday() {
        let today = Transaction.date(fromYYYYMMDD: 20_261_231)

        let form = ReceiptImport.newTransactionForm(
            order: order(total: 500, date: nil), lines: [], accountId: "acct-1", today: today
        )

        #expect(form.date == today)
        #expect(form.categoryId == nil)
        #expect(!form.categoryIsExplicit)
    }

    @Test func aMultiCategoryOrderBecomesASplitThatPassesTheStoresValidation() throws {
        let form = ReceiptImport.newTransactionForm(
            order: order(total: 11000),
            lines: [
                ReceiptCategoryLine(categoryId: "food", amountCents: 6600, itemNames: []),
                ReceiptCategoryLine(categoryId: nil, amountCents: 4400, itemNames: []),
            ],
            accountId: "acct-1"
        )

        #expect(form.categoryId == nil)
        #expect(form.splits.map(\.categoryId) == ["food", nil])
        #expect(form.splits.map(\.amount) == ["66.00", "44.00"])
        guard case .split(let amountCents, let lines) = try BudgetStore.plan(for: form) else {
            Issue.record("expected a split plan")
            return
        }
        #expect(amountCents == -11000)
        #expect(lines.map(\.amountCents) == [-6600, -4400])
    }

    /// Categorising an existing transaction must not move, rename or re-date it.
    @Test func splittingAnExistingTransactionKeepsItsOwnDetails() {
        let existing = transaction("tx", amount: -11000, date: 20_261_207)

        let form = ReceiptImport.updateForm(for: existing, order: order(total: 11000), lines: [
            ReceiptCategoryLine(categoryId: "food", amountCents: 6600, itemNames: []),
            ReceiptCategoryLine(categoryId: "home", amountCents: 4400, itemNames: []),
        ])

        #expect(form.accountId == "acct-1")
        #expect(form.type == .expense)
        #expect(form.amount == "110.00")
        #expect(form.payeeName == "AMZN Mktp")
        #expect(form.notes == "card 1234")
        #expect(Transaction.yyyymmdd(from: form.date) == 20_261_207)
        #expect(form.cleared)
        #expect(form.splits.map(\.amount) == ["66.00", "44.00"])
    }

    /// A charge pending without its tip is brought up to the receipt's total;
    /// one already at the total only needs its category set.
    @Test func aChargePendingWithoutItsTipTakesTheReceiptsTotal() {
        var tipped = order(total: 23798)
        tipped.tipCents = 3966
        let pending = transaction("pending", amount: -19832, categoryId: "old")
        let lines = [ReceiptCategoryLine(categoryId: "dining", amountCents: 23798, itemNames: [])]

        let form = ReceiptImport.updateForm(for: pending, order: tipped, lines: lines)

        #expect(ReceiptImport.needsForm(tipped, lines: lines, on: pending))
        #expect(!ReceiptImport.needsForm(tipped, lines: lines, on: transaction("settled", amount: -23798)))
        #expect(form.amount == "237.98")
        #expect(form.categoryId == "dining")
        // An order nobody categorised leaves the transaction's category alone.
        let uncategorised = [ReceiptCategoryLine(categoryId: nil, amountCents: 23798, itemNames: [])]
        #expect(ReceiptImport.updateForm(for: pending, order: tipped, lines: uncategorised).categoryId == "old")
    }
}
