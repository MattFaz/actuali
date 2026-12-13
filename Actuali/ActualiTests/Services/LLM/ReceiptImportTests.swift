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
        reconciled: Bool = false, isParent: Bool = false, parentId: String? = nil, transferId: String? = nil,
        payee: String = "AMZN Mktp"
    ) -> Transaction {
        Transaction(
            id: id, accountId: "acct-1", date: date, amount: amount,
            payeeId: "payee-1", payeeName: payee, categoryId: categoryId, categoryName: nil,
            notes: "card 1234", cleared: true, reconciled: reconciled, transferId: transferId,
            isParent: isParent, parentId: parentId, tombstone: false, sortOrder: 100
        )
    }

    // MARK: lines

    /// Items list pre-tax prices; the split has to add up to what was charged,
    /// so tax and shipping are shared out in proportion.
    @Test func taxAndShippingAreSharedOutInProportion() {
        let lines = ReceiptImport.merged(ReceiptImport.itemLines(for: order(total: 11000, items: [
            item("Olive oil", 6000, "food"),
            item("Dish soap", 4000, "home"),
        ])))

        #expect(lines == [
            ReceiptCategoryLine(categoryId: "food", amountCents: 6600, itemNames: ["Olive oil"]),
            ReceiptCategoryLine(categoryId: "home", amountCents: 4400, itemNames: ["Dish soap"]),
        ])
    }

    @Test func itemsInTheSameCategoryBecomeOneLine() {
        let lines = ReceiptImport.merged(ReceiptImport.itemLines(for: order(total: 3000, items: [
            item("Rice", 1000, "food"),
            item("Soap", 1000, "home"),
            item("Beans", 1000, "food"),
        ])))

        #expect(lines == [
            ReceiptCategoryLine(categoryId: "food", amountCents: 2000, itemNames: ["Rice", "Beans"]),
            ReceiptCategoryLine(categoryId: "home", amountCents: 1000, itemNames: ["Soap"]),
        ])
    }

    /// A split is rejected unless its lines add up exactly, so rounding must
    /// never lose or invent a cent.
    @Test(arguments: [100, 101, 1000, 4218, 9999, 12345])
    func linesAlwaysAddUpToTheTotal(_ total: Int) {
        let lines = ReceiptImport.merged(ReceiptImport.itemLines(for: order(total: total, items: [
            item("A", 333, "a"), item("B", 333, "b"), item("C", 334, nil),
        ])))

        #expect(lines.reduce(0) { $0 + $1.amountCents } == total)
        #expect(lines.allSatisfy { $0.amountCents >= 0 })
    }

    /// 10.00 over three equal items: the two spare cents go to the first lines.
    @Test func centsLostToRoundingGoToTheEarlierOfEqualLines() {
        let lines = ReceiptImport.merged(ReceiptImport.itemLines(for: order(total: 1001, items: [
            item("A", 100, "a"), item("B", 100, "b"), item("C", 100, "c"),
        ])))

        #expect(lines.map(\.amountCents) == [334, 334, 333])
    }

    @Test func anOrderWithoutPricedItemsIsOneUncategorisedLine() {
        let lines = ReceiptImport.merged(ReceiptImport.itemLines(for: order(total: 4218, items: [item("Mystery", 0, "food")])))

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

    /// Review lists every item with its own category, so one the model got
    /// wrong can be moved without taking its neighbours along. The lines
    /// still add up to what was charged.
    @Test func aDraftKeepsALinePerItemAndSavingMergesThem() {
        var draft = ReceiptDraft(order: order(total: 11000, items: [
            item("Olive oil", 4000, "food"), item("Bread", 2000, "food"), item("Soap", 4000, "home"),
        ]), transactions: [])

        #expect(draft.lines.map(\.itemNames) == [["Olive oil"], ["Bread"], ["Soap"]])
        #expect(draft.lines.map(\.amountCents) == [4400, 2200, 4400])

        draft.lines[1].categoryId = "home"
        let merged = ReceiptImport.merged(draft.lines)
        #expect(merged.map(\.categoryId) == ["food", "home"])
        #expect(merged.map(\.amountCents) == [4400, 6600])
    }

    /// A total the model misread can be corrected; the lines follow it.
    @Test func correctingTheTotalRefitsTheLines() {
        var draft = ReceiptDraft(order: order(total: 11000, items: [
            item("Olive oil", 6000, "food"), item("Soap", 4000, "home"),
        ]), transactions: [])

        draft.setTotal(5500)
        #expect(draft.order.totalCents == 5500)
        #expect(draft.lines.map(\.amountCents) == [3300, 2200])

        draft.setTotal(0)
        #expect(draft.order.totalCents == 5500)
    }

    /// A total and a line both misread as something huge must not crash the
    /// division of one by the other.
    @Test func hugeAmountsAreScaledWithoutOverflowing() {
        let huge = 4_000_000_000_000_000
        let lines = [
            ReceiptCategoryLine(categoryId: "a", amountCents: huge, itemNames: []),
            ReceiptCategoryLine(categoryId: "b", amountCents: huge, itemNames: []),
        ]

        let scaled = ReceiptImport.scaled(lines, to: huge)

        #expect(scaled.map(\.amountCents) == [huge / 2, huge / 2])
    }

    /// A correction to the total has to be a plausible amount.
    @Test func anImplausibleTotalIsNotTaken() {
        var draft = ReceiptDraft(order: order(total: 11000, items: [item("Soap", 4000, "home")]), transactions: [])

        draft.setTotal(ReceiptPrompt.maxCents + 1)

        #expect(draft.order.totalCents == 11000)
    }

    /// The same transaction can be found by its amount and again by its
    /// date. It is offered once.
    @Test func aTransactionFoundTwiceIsOfferedOnce() {
        let exact = transaction("exact", amount: -4218, date: 20_261_205)
        let close = transaction("close", amount: -4500, date: 20_261_205)

        let draft = ReceiptDraft(order: order(total: 4218), transactions: [exact, close, exact, close])

        #expect(draft.candidates.map(\.id) == ["exact"])
        #expect(draft.closeMatches.map(\.id) == ["close"])
    }

    // MARK: a charge of another amount

    /// A restaurant bill photographed before the tip was written on it is
    /// charged for more than it shows. Charges within a few days and within a
    /// tip of the total are offered apart from the exact matches.
    @Test func chargesAroundTheDateAndWithinATipOfTheTotalAreCloseMatches() {
        let bill = order(total: 7124)
        let withTip = transaction("with tip", amount: -8549, date: 20_261_205)
        let pending = transaction("pending", amount: -5936, date: 20_261_206)
        let exact = transaction("exact", amount: -7124, date: 20_261_205)
        let tooMuch = transaction("too much", amount: -9300, date: 20_261_205)
        let tooLate = transaction("too late", amount: -8549, date: 20_261_209)
        let split = transaction("split", amount: -8549, date: 20_261_205, isParent: true)

        let close = ReceiptImport.closeMatches(
            for: bill, among: [pending, tooMuch, exact, tooLate, withTip, split]
        )

        #expect(close.map(\.id) == ["with tip", "pending"])
        #expect(ReceiptImport.candidates(for: bill, among: [withTip, exact]).map(\.id) == ["exact"])
        // With no date there is nothing but the amount to go on.
        #expect(ReceiptImport.closeMatches(for: order(total: 7124, date: nil), among: [withTip]).isEmpty)
    }

    /// Without an equal amount, only a lone charge within a day of the order
    /// is preselected; an exact match always wins.
    @Test func aLoneCloseMatchOnTheDayIsPreselected() {
        let bill = order(total: 7124)
        let withTip = transaction("with tip", amount: -8549, date: 20_261_206)
        let another = transaction("another", amount: -8000, date: 20_261_205)
        let later = transaction("later", amount: -8549, date: 20_261_208)
        let exact = transaction("exact", amount: -7124, date: 20_261_207)

        #expect(ReceiptDraft(order: bill, transactions: [withTip]).target == .existing(transactionId: "with tip"))
        #expect(ReceiptDraft(order: bill, transactions: [withTip, another]).target == .new)
        #expect(ReceiptDraft(order: bill, transactions: [later]).target == .new)
        #expect(ReceiptDraft(order: bill, transactions: [later]).closeMatches.map(\.id) == ["later"])
        #expect(ReceiptDraft(order: bill, transactions: [withTip, exact]).target == .existing(transactionId: "exact"))
        #expect(ReceiptDraft(order: bill, transactions: [withTip], claimed: ["with tip"]).target == .new)
        #expect(ReceiptDraft(order: bill, transactions: [withTip]).matchedTransaction?.id == "with tip")
    }

    /// What was charged is what was really paid, so a close match keeps its
    /// amount, above the receipt or below it, and the receipt's lines are
    /// fitted to it. The user can still choose the receipt's total.
    @Test func aCloseMatchKeepsItsAmountUnlessToldOtherwise() {
        let bill = order(total: 7124)
        let withTip = transaction("with tip", amount: -8549, date: 20_261_205)
        let lines = [
            ReceiptCategoryLine(categoryId: "dining", amountCents: 5343, itemNames: []),
            ReceiptCategoryLine(categoryId: "drinks", amountCents: 1781, itemNames: []),
        ]

        #expect(ReceiptImport.appliedAmount(bill, on: withTip) == 8549)
        #expect(ReceiptImport.appliedAmount(bill, on: withTip, keepingCharged: false) == 7124)
        // Lower than the receipt and not its pre-tip amount: a weak match,
        // which must not rewrite the bank's amount unless the user says so.
        #expect(ReceiptImport.appliedAmount(bill, on: transaction("lower", amount: -5936)) == 5936)
        #expect(ReceiptImport.appliedAmount(bill, on: transaction("lower", amount: -5936), keepingCharged: false) == 7124)

        let kept = ReceiptImport.updateForm(for: withTip, order: bill, lines: lines)
        #expect(kept.amount == "85.49")
        #expect(kept.splits.map(\.amount) == ["64.12", "21.37"])
        let changed = ReceiptImport.updateForm(for: withTip, order: bill, lines: lines, keepingCharged: false)
        #expect(changed.amount == "71.24")
        #expect(changed.splits.map(\.amount) == ["53.43", "17.81"])

        // One category is still a change to write; with none, and the amount
        // kept, there is nothing to write.
        let single = [ReceiptCategoryLine(categoryId: "dining", amountCents: 7124, itemNames: [])]
        let uncategorised = [ReceiptCategoryLine(categoryId: nil, amountCents: 7124, itemNames: [])]
        #expect(ReceiptImport.changes(bill, lines: single, on: withTip))
        #expect(!ReceiptImport.changes(bill, lines: uncategorised, on: withTip))
        #expect(ReceiptImport.changes(bill, lines: uncategorised, on: withTip, keepingCharged: false))
    }

    /// The days to fetch before looking for close matches, across a month end.
    @Test func closeMatchesAreLookedForAFewDaysEitherSide() {
        #expect(ReceiptImport.closeMatchDates(for: order(total: 100, date: 20_261_130)) == 20_261_127...20_261_203)
        #expect(ReceiptImport.closeMatchDates(for: order(total: 100, date: nil)) == nil)
    }

    // MARK: the payee

    @Test(arguments: [
        ("Amazon", "Amazon.com", true),
        ("McDonald's", "MCDONALDS #123", true),
        ("The Home Depot", "HOME DEPOT 4721", true),
        ("Café Nero", "CAFE NERO", true),
        ("The Keg", "The Bay", false),
        ("Store 123", "Shop 123", false),
        ("Amazon", "AMZN Mktp", true),
        ("Costco Wholesale", "CSTCO WHSE", true),
        ("Starbucks", "Shell", false),
        // Nothing to compare rules nothing out.
        ("", "Amazon", true),
        ("H-E-B", "HEB #412", true),
    ] as [(String, String, Bool)])
    func aPayeeMatchesWhenTheNamesShareAWord(_ read: String, _ booked: String, _ expected: Bool) {
        let order = ReceiptOrder(payee: read, date: nil, totalCents: 100, items: [])

        #expect(ReceiptImport.payeeMatches(order, transaction("tx", payee: booked)) == expected)
    }

    /// A payee renamed in the budget is still known by the bank's text.
    @Test func aPayeeMatchesOnWhatTheBankCalledIt() {
        var renamed = transaction("tx", payee: "Groceries run")
        renamed.importedPayee = "WHOLEFDS MKT 10234 WHOLE FOODS"
        let order = ReceiptOrder(payee: "Whole Foods Market", date: nil, totalCents: 100, items: [])

        #expect(ReceiptImport.payeeMatches(order, renamed))
    }

    /// Of several charges of the order's amount, the one from its payee is
    /// listed first and preselected, though another is nearer and still
    /// needs a category.
    @Test func amongEqualAmountsTheOrdersPayeeComesFirst() {
        let elsewhere = transaction("elsewhere", date: 20_261_205, payee: "Shell")
        let amazon = transaction("amazon", date: 20_261_209, categoryId: "shopping", payee: "Amazon.com")

        let draft = ReceiptDraft(order: order(total: 4218), transactions: [elsewhere, amazon])

        #expect(draft.candidates.map(\.id) == ["amazon", "elsewhere"])
        #expect(draft.target == .existing(transactionId: "amazon"))
        // Undated, the payee is what makes it the only one.
        #expect(ReceiptDraft(order: order(total: 4218, date: nil), transactions: [elsewhere, amazon]).target
            == .existing(transactionId: "amazon"))
    }

    /// A charge of another amount is only offered when it is from the
    /// order's payee: one that merely falls near the order isn't.
    @Test func aCloseMatchHasToBeFromTheOrdersPayee() {
        let bill = order(total: 7124)
        let nearby = transaction("nearby", amount: -8000, date: 20_261_205, payee: "Shell")
        let withTip = transaction("with tip", amount: -8549, date: 20_261_206, payee: "Amazon.com")

        #expect(ReceiptImport.closeMatches(for: bill, among: [nearby, withTip]).map(\.id) == ["with tip"])
        #expect(ReceiptDraft(order: bill, transactions: [nearby]).closeMatches.isEmpty)
        #expect(ReceiptDraft(order: bill, transactions: [nearby]).target == .new)
    }

    /// An order whose payee wasn't read can't be held to it: a charge near
    /// its date and amount is still offered.
    @Test func anOrderWithNoPayeeReadStillFindsCloseMatches() {
        let unread = ReceiptOrder(payee: "", date: 20_261_205, totalCents: 7124, items: [])
        let withTip = transaction("with tip", amount: -8549, date: 20_261_205, payee: "Shell")

        #expect(ReceiptImport.closeMatches(for: unread, among: [withTip]).map(\.id) == ["with tip"])
    }

    /// Correcting the payee in review matches the order again: what is
    /// offered follows the new name, and where the order goes stays put.
    @Test func correctingThePayeeMatchesAgain() {
        let shell = transaction("shell", amount: -8000, date: 20_261_205, payee: "Shell")
        let amazon = transaction("amazon", amount: -8549, date: 20_261_205, payee: "Amazon.com")
        let sameShell = transaction("same shell", amount: -7124, date: 20_261_206, payee: "Shell")
        let sameAmazon = transaction("same amazon", amount: -7124, date: 20_261_209, payee: "Amazon.com")
        var draft = ReceiptDraft(
            order: ReceiptOrder(payee: "", date: 20_261_205, totalCents: 7124, items: []),
            transactions: [shell, amazon, sameShell, sameAmazon]
        )
        #expect(draft.closeMatches.map(\.id) == ["shell", "amazon"])
        #expect(draft.candidates.map(\.id) == ["same shell", "same amazon"])
        draft.target = .new

        draft.setPayee("Amazon")

        #expect(draft.order.payee == "Amazon")
        #expect(draft.closeMatches.map(\.id) == ["amazon"])
        #expect(draft.candidates.map(\.id) == ["same amazon", "same shell"])
        #expect(draft.target == .new)
    }

    /// A match the corrected payee no longer offers isn't left selected.
    @Test func aMatchTheCorrectedPayeeRulesOutIsLetGo() {
        let shell = transaction("shell", amount: -8000, date: 20_261_205, payee: "Shell")
        var draft = ReceiptDraft(
            order: ReceiptOrder(payee: "", date: 20_261_205, totalCents: 7124, items: []),
            transactions: [shell]
        )
        #expect(draft.target == .existing(transactionId: "shell"))

        draft.setPayee("Amazon")

        #expect(draft.closeMatches.isEmpty)
        #expect(draft.target == .new)
    }

    // MARK: a new transaction's account

    private let visa = Account(id: "visa", name: "Visa", type: .checking, offBudget: false, closed: false, sortOrder: 0, balance: 0)

    /// No account is assumed for a new transaction. One picked for an order
    /// is given to the others still without, and each can then be changed
    /// on its own.
    @Test func aNewTransactionNeedsAnAccountAndSharesTheOnePicked() {
        var drafts = [order(total: 100), order(total: 200), order(total: 300)].map {
            ReceiptDraft(order: $0, transactions: [])
        }
        #expect(drafts.map { $0.needsAccount(in: [visa]) } == [true, true, true])

        ReceiptImport.setAccount("visa", for: drafts[1].id, in: &drafts)
        #expect(drafts.map(\.newAccountId) == ["visa", "visa", "visa"])
        #expect(drafts.map { $0.needsAccount(in: [visa]) } == [false, false, false])

        ReceiptImport.setAccount("amex", for: drafts[0].id, in: &drafts)
        #expect(drafts.map(\.newAccountId) == ["amex", "visa", "visa"])
    }

    @Test func aSharedAccountMustStillBeOpenAndOnBudget() {
        var draft = ReceiptDraft(order: order(total: 100), transactions: [])
        draft.newAccountId = visa.id
        var account = visa
        #expect(draft.needsAccount(in: []))
        account.closed = true
        #expect(draft.needsAccount(in: [account]))
        account.closed = false
        account.offBudget = true
        #expect(draft.needsAccount(in: [account]))
    }

    @Test func mergingKeepsOnlyAnAgreedAccount() async {
        var drafts = [100, 200].map { ReceiptDraft(order: order(total: $0), transactions: []) }
        ReceiptImport.setAccount(visa.id, for: drafts[0].id, in: &drafts)
        let agreed = await ReceiptImport.mergedDraft(at: 1, in: drafts) { _ in [] }
        #expect(agreed.newAccountId == visa.id)

        drafts[1].newAccountId = "amex"
        let conflicting = await ReceiptImport.mergedDraft(at: 1, in: drafts) { _ in [] }
        #expect(conflicting.newAccountId == nil)
    }

    /// Only an order being added needs an account.
    @Test func anOrderThatIsMatchedOrSkippedNeedsNoAccount() {
        var skipped = ReceiptDraft(order: order(total: 4218), transactions: [])
        skipped.target = .skip

        #expect(!skipped.needsAccount(in: []))
        #expect(!ReceiptDraft(order: order(total: 4218), transactions: [transaction("tx")]).needsAccount(in: []))
    }

    // MARK: stitched orders

    /// Two photos of one long order: items both show are kept once, as the
    /// earlier photo read them, and the grand total beats a missing one.
    @Test func mergingAnOrderWithItsContinuation() {
        var first = ReceiptOrder(payee: "", date: nil, totalCents: 0, items: [
            item("Diapers", 4799, "baby"), item("Charger", 3599, nil),
        ])
        first.photoIndexes = [0]
        var second = ReceiptOrder(payee: "Amazon", date: 20_261_203, totalCents: 10903, items: [
            item("Charger", 1100, "tech"), item("Dog Toy", 1249, "pets"),
        ], tipCents: 0)
        second.photoIndexes = [1]

        let merged = first.merging(second)

        #expect(merged.payee == "Amazon")
        #expect(merged.date == 20_261_203)
        #expect(merged.totalCents == 10903)
        #expect(merged.items == [item("Diapers", 4799, "baby"), item("Charger", 3599, nil), item("Dog Toy", 1249, "pets")])
        #expect(merged.photoIndexes == [0, 1])
        #expect(second.merging(first).totalCents == 10903)
    }

    /// A piece without a tip reads it as 0, which must not hide the tip
    /// another piece shows.
    @Test func mergingKeepsTheTipEitherPieceShows() {
        var first = order(total: 0)
        first.tipCents = 0
        var second = order(total: 23798)
        second.tipCents = 3966

        #expect(first.merging(second).tipCents == 3966)
        #expect(second.merging(first).tipCents == 3966)
    }

    /// Each draft is applied to the transaction as it was before any of
    /// them, so two on one transaction would split it twice.
    @Test func transactionsTwoDraftsWouldUpdateAreFound() {
        let charge = transaction("charge")
        var first = ReceiptDraft(order: order(total: 4218), transactions: [charge])
        var second = ReceiptDraft(order: order(total: 4218), transactions: [charge])
        first.target = .existing(transactionId: "charge")
        second.target = .new

        #expect(ReceiptImport.sharedTargets([first, second]).isEmpty)
        second.target = .existing(transactionId: "charge")
        #expect(ReceiptImport.sharedTargets([first, second]) == ["charge"])
        first.target = .skip
        #expect(ReceiptImport.sharedTargets([first, second]).isEmpty)
    }

    /// Two orders merged into one aren't preselected onto a charge a third
    /// order is already set to update.
    @Test func aMergedDraftLeavesAnotherOrdersChargeAlone() async {
        let charge = transaction("charge")
        var drafts = [4218, 4218, 4218].map { ReceiptDraft(order: order(total: $0), transactions: []) }
        drafts[2].target = .existing(transactionId: "charge")

        let merged = await ReceiptImport.mergedDraft(at: 1, in: drafts) { _ in [charge] }
        let alone = await ReceiptImport.mergedDraft(at: 1, in: Array(drafts.prefix(2))) { _ in [charge] }

        #expect(merged.target == .new)
        #expect(merged.candidates.map(\.id) == ["charge"])
        #expect(alone.target == .existing(transactionId: "charge"))
    }

    /// A refund or a misread total has no charge to match or add.
    @Test func ordersWithoutAPositiveTotalAreLeftOut() async {
        let drafts = await ReceiptImport.drafts(for: [order(total: -1250), order(total: 0), order(total: 4218)]) { _ in [] }

        #expect(drafts.map(\.order.totalCents) == [4218])
    }

    /// The model is only offered categories the user could pick by hand, and
    /// the group name is what tells two "Other" categories apart.
    @Test func theModelIsOfferedVisibleExpenseCategoriesNamedWithTheirGroup() {
        func category(_ id: String, _ name: String, hidden: Bool = false) -> Actuali.Category {
            Actuali.Category(id: id, name: name, groupId: "g", isIncome: false, hidden: hidden, sortOrder: 0)
        }
        func group(_ name: String, isIncome: Bool = false, hidden: Bool = false, _ categories: [Actuali.Category]) -> CategoryGroup {
            CategoryGroup(id: name, name: name, isIncome: isIncome, hidden: hidden, sortOrder: 0, categories: categories)
        }

        let options = AICategory.spendable(in: [
            group("Everyday", [category("food", "Groceries"), category("old", "Retired", hidden: true)]),
            group("Income", isIncome: true, [category("pay", "Salary")]),
            group("Archive", hidden: true, [category("gone", "Gone")]),
            group("Home", [category("other", "Other")]),
        ])

        #expect(options == [
            AICategory(id: "food", name: "Everyday: Groceries"),
            AICategory(id: "other", name: "Home: Other"),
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

        let uncategorised = [ReceiptCategoryLine(categoryId: nil, amountCents: 23798, itemNames: [])]
        #expect(ReceiptImport.keepsChargedAmount(tipped, on: pending) == false)
        #expect(ReceiptImport.changes(tipped, lines: uncategorised, on: pending))
        #expect(!ReceiptImport.changes(tipped, lines: uncategorised, on: transaction("settled", amount: -23798)))
        #expect(form.amount == "237.98")
        #expect(form.categoryId == "dining")
        // An order nobody categorised leaves the transaction's category alone.
        #expect(ReceiptImport.updateForm(for: pending, order: tipped, lines: uncategorised).categoryId == "old")
    }
}
