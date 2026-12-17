import Testing
@testable import Actuali

struct UnusualSpendingTests {
    private let today = DayDate(year: 2026, month: 1, day: 14)
    private func tx(_ date: Int, _ amount: Int = -1000) -> Transaction {
        Transaction(id: String(date), accountId: "a", date: date, amount: amount,
                    payeeId: "p", payeeName: "Cafe", categoryId: "c", categoryName: "Food",
                    cleared: true, reconciled: false, isParent: false, tombstone: false)
    }

    private var history: [Transaction] {
        [tx(20_251_001), tx(20_251_101, -9000), tx(20_251_201)]
    }

    @Test func comparesAgainstThreeCompleteMonthsAcrossYearBoundary() {
        let rows = history + [tx(20_250_930, -9000), tx(20_260_114, -2000), tx(20_260_115, -9000)]
        #expect(UnusualSpending.alerts(rows, today: today) == [
            UnusualSpending(id: "category.c", name: "Food", transactionDate: nil, amount: 2000, median: 1000),
            UnusualSpending(id: "transaction.20260114", name: "Cafe", transactionDate: 20_260_114, amount: 2000, median: 1000),
        ])
    }

    @Test func sparseHistoryAndTransfers() {
        var paired = tx(20_251_202)
        paired.transferId = "other"
        var unpaired = tx(20_251_203)
        unpaired.transferAcct = "other"
        #expect(UnusualSpending.alerts(history.dropLast() + [paired, unpaired, tx(20_260_101, -5000)], today: today).isEmpty)
        #expect(UnusualSpending.alerts(history + [paired, unpaired, tx(20_260_101)], today: today).isEmpty)
    }

    @Test func ignoresCurrentTransfersAndRequiresDoubleTheMedianPurchase() {
        var paired = tx(20_260_102, -9000)
        paired.transferId = "other"
        var unpaired = tx(20_260_103, -9000)
        unpaired.transferAcct = "other"
        var purchase = tx(20_260_104, -2999)
        purchase.categoryId = nil
        let rows = history + [tx(20_251_202, -2000), paired, unpaired]
        #expect(UnusualSpending.alerts(rows + [purchase], today: today).isEmpty)
        purchase.amount = -3000
        #expect(UnusualSpending.alerts(rows + [purchase], today: today).map(\.median) == [1500])
    }

    @Test func unrepresentableSpendingIsSkipped() {
        #expect(UnusualSpending.alerts(history + [tx(20_260_101, .min)], today: today).isEmpty)
    }

    @Test func netsRefundsAndCountsSplitChildrenOnce() {
        var child = tx(20_260_101, -2500)
        child.parentId = "parent"
        var parent = tx(20_260_102, -2500)
        parent.isParent = true
        let rows = history + [child, parent, tx(20_260_103, 1000)]
        #expect(UnusualSpending.alerts(rows, today: today).map(\.amount) == [1500])
        #expect(UnusualSpending.alerts(rows + [tx(20_260_104, 1)], today: today).isEmpty)
    }
}
