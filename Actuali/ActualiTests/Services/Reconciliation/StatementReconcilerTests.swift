import Foundation
import Testing
@testable import Actuali

struct StatementReconcilerTests {
    private func makeTx(
        id: String,
        date: Int,
        amount: Int,
        payee: String? = nil,
        cleared: Bool = false,
        reconciled: Bool = false,
        financialId: String? = nil
    ) -> Transaction {
        Transaction(
            id: id,
            accountId: "acct-1",
            date: date,
            amount: amount,
            payeeId: nil,
            payeeName: payee,
            categoryId: nil,
            categoryName: nil,
            notes: nil,
            cleared: cleared,
            reconciled: reconciled,
            transferId: nil,
            isParent: false,
            parentId: nil,
            tombstone: false,
            sortOrder: nil,
            importedPayee: nil,
            financialId: financialId
        )
    }

    private func makeDoc(
        _ lines: [StatementLine],
        start: Int = 20_260_401,
        end: Int = 20_260_430,
        closing: Int? = nil
    ) -> StatementDocument {
        StatementDocument(
            periodStart: start,
            periodEnd: end,
            openingBalanceCents: nil,
            closingBalanceCents: closing,
            isCreditCard: false,
            lines: lines,
            validation: StatementValidation(status: .passed, order: .ascending, checked: 1, matched: 1, issues: [])
        )
    }

    @Test func matchesWithinSevenDaysAndRejectsEightDays() {
        let doc = makeDoc([
            StatementLine(id: "s1", date: 20_260_410, amountCents: -1000, payee: "Coffee", rawDescription: "Coffee"),
            StatementLine(id: "s2", date: 20_260_420, amountCents: -2000, payee: "Gym", rawDescription: "Gym"),
        ])
        let existing = [
            makeTx(id: "t1", date: 20_260_403, amount: -1000, payee: "Coffee"), // -7 days -> match
            makeTx(id: "t2", date: 20_260_412, amount: -2000, payee: "Gym"), // -8 days -> no match
        ]

        let result = StatementReconciler.build(statement: doc, existing: existing)
        #expect(result.matched.count == 1)
        #expect(result.matched[0].existing.id == "t1")
        #expect(result.matched[0].dayDifference == 7)
        #expect(result.missingInActuali.map(\.id) == ["s2"])
        #expect(result.missingOnStatement.map(\.id) == ["t2"])
    }

    @Test func tiesSameAmountOneToOneByNearestDateThenPayee() {
        let doc = makeDoc([
            StatementLine(id: "s1", date: 20_260_410, amountCents: -500, payee: "Cafe", rawDescription: "Cafe"),
            StatementLine(id: "s2", date: 20_260_411, amountCents: -500, payee: "Bakery", rawDescription: "Bakery"),
        ])
        let existing = [
            makeTx(id: "t1", date: 20_260_410, amount: -500, payee: "Bakery"),
            makeTx(id: "t2", date: 20_260_410, amount: -500, payee: "Cafe"),
        ]

        let result = StatementReconciler.build(statement: doc, existing: existing)
        #expect(result.matched.count == 2)
        let byLine = Dictionary(uniqueKeysWithValues: result.matched.map { ($0.statementLine.id, $0.existing.id) })
        #expect(byLine["s1"] == "t2")
        #expect(byLine["s2"] == "t1")
    }

    @Test func keepsAlreadyReconciledRowsInReadOnlyBucket() {
        let doc = makeDoc([
            StatementLine(id: "s1", date: 20_260_410, amountCents: -1000, payee: "Rent", rawDescription: "Rent"),
        ])
        let existing = [makeTx(id: "t1", date: 20_260_410, amount: -1000, payee: "Rent", cleared: true, reconciled: true)]

        let result = StatementReconciler.build(statement: doc, existing: existing)
        #expect(result.matched.isEmpty)
        #expect(result.alreadyReconciled.count == 1)
        #expect(result.alreadyReconciled[0].existing.id == "t1")
    }

    @Test func bufferTransactionsOutsidePeriodAreNotFlaggedMissing() {
        let doc = makeDoc([], start: 20_260_405, end: 20_260_420)
        let existing = [
            makeTx(id: "t-before", date: 20_260_403, amount: -500),
            makeTx(id: "t-inside", date: 20_260_410, amount: -600),
            makeTx(id: "t-after", date: 20_260_422, amount: -700),
        ]

        let result = StatementReconciler.build(statement: doc, existing: existing)
        #expect(result.missingOnStatement.map(\.id) == ["t-inside"])
    }

    @Test func flipSignsAndManualPairingUpdateProjectedBalance() {
        let doc = makeDoc([
            StatementLine(id: "s1", date: 20_260_410, amountCents: 1500, payee: "Dinner", rawDescription: "Dinner"),
            StatementLine(id: "s2", date: 20_260_412, amountCents: 500, payee: "FX Fee", rawDescription: "FX Fee"),
        ], closing: -2000)
        let existing = [
            makeTx(id: "t1", date: 20_260_410, amount: -1500, payee: "Dinner", cleared: false),
            makeTx(id: "t2", date: 20_260_412, amount: -480, payee: "FX Fee", cleared: true),
        ]

        var draft = StatementReconcileDraft(statement: doc, existingTransactions: existing)
        draft.rebuildMatches()
        #expect(draft.matched.isEmpty)

        draft.flipSigns()
        #expect(draft.matched.count == 1)
        #expect(draft.matched[0].existing.id == "t1")
        #expect(draft.missingInActuali.map(\.id) == ["s2"])
        #expect(draft.missingOnStatement.map(\.id) == ["t2"])

        // Current cleared balance is -480 (t2). Adding s2 (-500) + clearing t1 (-1500) = -2480.
        #expect(draft.projectedClearedBalance(currentClearedCents: -480) == -2480)

        // Manual pair s2 with t2 (FX tip difference) -> nothing left to add.
        draft.pairManually(statementLineId: "s2", transactionId: "t2")
        #expect(draft.missingInActuali.isEmpty)
        #expect(draft.missingOnStatement.isEmpty)
        #expect(draft.matched.contains { $0.isManual && $0.existing.id == "t2" })
    }

    @Test func rebuildMatchesPreservesPerRowChoices() {
        let doc = makeDoc([
            StatementLine(id: "s1", date: 20_260_410, amountCents: -1000, payee: "Coffee", rawDescription: "Coffee"),
            StatementLine(id: "s2", date: 20_260_411, amountCents: -2000, payee: "Books", rawDescription: "Books"),
        ])
        let existing = [
            makeTx(id: "t1", date: 20_260_410, amount: -1000, payee: "Coffee"),
            makeTx(id: "t2", date: 20_260_412, amount: -500, payee: "Extra"),
        ]

        var draft = StatementReconcileDraft(statement: doc, existingTransactions: existing)
        draft.rebuildMatches()
        draft.matched[0].isIncluded = false
        draft.missingInActuali[0].shouldAdd = false
        draft.missingOnStatement[0].action = .delete

        draft.rebuildMatches()
        #expect(draft.matched[0].isIncluded == false)
        #expect(draft.missingInActuali[0].shouldAdd == false)
        #expect(draft.missingOnStatement[0].action == .delete)
    }

    /// `currentClearedCents` stops at the statement's last day, so a matched
    /// row dated after it has to be added even when it is already cleared.
    @Test func projectedBalanceCountsMatchesDatedAfterTheStatement() {
        let doc = makeDoc([
            StatementLine(id: "s1", date: 20_260_429, amountCents: -1000, payee: "Gym", rawDescription: "Gym"),
            StatementLine(id: "s2", date: 20_260_430, amountCents: -2000, payee: "Rent", rawDescription: "Rent"),
        ])
        var draft = StatementReconcileDraft(statement: doc, existingTransactions: [
            makeTx(id: "t1", date: 20_260_502, amount: -1000, payee: "Gym", cleared: true),
            makeTx(id: "t2", date: 20_260_503, amount: -2000, payee: "Rent", cleared: true, reconciled: true),
        ])
        draft.rebuildMatches()
        #expect(draft.projectedClearedBalance(currentClearedCents: 10000) == 7000)
    }
}
