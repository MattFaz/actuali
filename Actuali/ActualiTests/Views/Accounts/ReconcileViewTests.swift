import Foundation
import Testing
@testable import Actuali

struct ReconcileViewTests {
    @Test func plainAmountUsesTheSelectedSign() {
        #expect(ReconcileView.resolvedTargetCents(from: "200.00", isNegative: false) == 20000)
        #expect(ReconcileView.resolvedTargetCents(from: "200.00", isNegative: true) == -20000)
    }

    @Test func invalidAmountHasNoTarget() {
        #expect(ReconcileView.resolvedTargetCents(from: "", isNegative: false) == nil)
        #expect(ReconcileView.resolvedTargetCents(from: "not an amount", isNegative: false) == nil)
    }

    @Test func messageFollowsTheSignedDifference() {
        func message(_ target: Int?, _ cleared: Int?) -> String {
            ReconcileView.message(targetCents: target, clearedBalance: cleared) { "\($0)" }
        }
        #expect(message(nil, 100) == String(localized: "reconcile.balancePrompt"))
        #expect(message(100, nil) == String(localized: "reconcile.balancePrompt"))
        #expect(message(100, 100) == String(localized: "reconcile.allReconciled"))
        #expect(message(150, 100) == String(format: String(localized: "reconcile.adjustmentAdds"), "50"))
        #expect(message(50, 100) == String(format: String(localized: "reconcile.adjustmentSubtracts"), "50"))
        #expect(message(-300, -100) == String(format: String(localized: "reconcile.adjustmentSubtracts"), "200"))
    }
}
