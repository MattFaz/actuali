import Foundation
import Testing
@testable import Actuali

struct BillScanTests {
    @Test func usesOutstandingBalanceAndDueDate() throws {
        let draft = try #require(BillScan.parse([
            "TAX INVOICE", "River Energy", "Invoice date: 2026-02-01",
            "Total $200.00", "Amount Due:", "$123.45", "Due Date", "2026-02-28",
        ]))
        #expect(draft.merchant == "River Energy")
        #expect(draft.cents == 12345)
        #expect(Transaction.yyyymmdd(from: draft.dueDate) == 20_260_228)
    }

    @Test func billingPeriodIsNotAnIssuer() {
        let bill = ["From 01 Mar 2026 to 31 Mar 2026", "Amount due $25", "Due 2026-04-14"]
        #expect(BillScan.parse(bill) == nil)
        #expect(BillScan.parse(["River Energy"] + bill)?.merchant == "River Energy")
        #expect(BillScan.parse(["From: North Water"] + bill)?.merchant == "North Water")
    }

    @Test func labelledMerchantAndLocalDate() throws {
        let draft = try #require(BillScan.parse([
            "Bill to: Customer", "Supplier: North Water", "Balance due 1.234,56 €", "Pay by 02/03/2027",
        ], locale: Locale(identifier: "en_AU")))
        #expect(draft.merchant == "North Water")
        #expect(draft.cents == 123_456)
        #expect(Transaction.yyyymmdd(from: draft.dueDate) == 20_270_302)
    }

    @Test func parsesNamedMonthsAndUSDates() throws {
        for date in ["March 8, 2027", "8 March 2027", "03/08/2027"] {
            let draft = try #require(BillScan.parse([
                "Invoice #410", "Green Energy", "Total USD 78.50", "Payment due date: \(date)",
            ], locale: Locale(identifier: "en_US")))
            #expect(Transaction.yyyymmdd(from: draft.dueDate) == 20_270_308)
        }
    }

    @Test func recognizesTranslatedLabels() throws {
        let draft = try #require(BillScan.parse([
            "Rechnung", "Stadtwerke", "Zu zahlen: 95,02 €", "Fällig am: 25.03.2027",
        ], locale: Locale(identifier: "de_DE")))
        #expect(draft.merchant == "Stadtwerke")
        #expect(draft.cents == 9502)
        #expect(Transaction.yyyymmdd(from: draft.dueDate) == 20_270_325)
    }

    @Test func rejectsIncompleteOrUnpayableBills() {
        let lines = ["River Energy", "Total $20", "Invoice date 2026-02-01"]
        #expect(BillScan.parse(lines) == nil)
        #expect(BillScan.parse(["Invoice", "Total $10", "Due 2026-02-28"]) == nil)
        #expect(BillScan.parse(lines + ["Due 31/12"]) == nil)
        #expect(BillScan.parse(lines + ["Due 2026-02-30"]) == nil)
        #expect(BillScan.parse(lines + ["Due 29.02.2027"], locale: Locale(identifier: "de_DE")) == nil)
        #expect(BillScan.parse(lines + ["Due 29.02.2028"], locale: Locale(identifier: "de_DE")) != nil)
        for amount in ["0", "-$20", "($20)", "23/10/2026", "12.3.4", "20 or 30", String(repeating: "9", count: 400)] {
            #expect(BillScan.parse(lines + ["Due 2026-02-28", "Amount due \(amount)"]) == nil)
        }
    }

    @Test func rejectsInvalidPhoto() async throws {
        let draft = try await BillScan.read(Data([1, 2, 3]))
        #expect(draft == nil)
    }
}
