import Testing
@testable import Actuali

struct ReconcileViewTests {
    @Test func plainAmountUsesTheSelectedSign() {
        #expect(ReconcileView.resolvedTargetCents(from: "200.00", isNegative: false) == 20_000)
        #expect(ReconcileView.resolvedTargetCents(from: "200.00", isNegative: true) == -20_000)
    }

    @Test func negativeCalculatorResultKeepsItsOwnSign() {
        #expect(ReconcileView.resolvedTargetCents(from: "-200.00", isNegative: false) == -20_000)
        #expect(ReconcileView.resolvedTargetCents(from: "-200.00", isNegative: true) == -20_000)
    }

    @Test func invalidAmountHasNoTarget() {
        #expect(ReconcileView.resolvedTargetCents(from: "", isNegative: false) == nil)
        #expect(ReconcileView.resolvedTargetCents(from: "not an amount", isNegative: false) == nil)
    }

    @Test func messageKeyFollowsTheSignedDifference() {
        #expect(ReconcileView.messageKey(targetCents: nil, clearedBalance: 100) == "reconcile.balancePrompt")
        #expect(ReconcileView.messageKey(targetCents: 100, clearedBalance: 100) == "reconcile.allReconciled")
        #expect(ReconcileView.messageKey(targetCents: 150, clearedBalance: 100) == "reconcile.adjustmentAdds")
        #expect(ReconcileView.messageKey(targetCents: 50, clearedBalance: 100) == "reconcile.adjustmentSubtracts")
    }
}
