import Foundation
import Testing
import UIKit
@testable import Actuali

struct SharedTransactionTests {
    @Test func orderUsesFinalPriceAndDoesNotKeepEmail() async throws {
        let order = """
        From: Paper Shop <sales@example.invalid>
        Order received #4567
        Subtotal USD 10.00
        Shipping USD 2
        Order total: EUR 12.00
        See our refund policy
        """
        let item = try await SharedTransaction.parse(order).toPendingImport(originBudgetId: "demo")
        #expect(item.payee == "Paper Shop")
        #expect(item.amount == 12)
        #expect(item.sourceCurrencyCode == "EUR")
        #expect(!item.isIncome)
        #expect(item.rawText.isEmpty)
        #expect(item.originBudgetId == "demo")
    }

    @Test func bookingPrefersDepositToStayTotal() async throws {
        let booking = "Hotel: Seaside Inn\nBooking total: £400\nAmount paid:\n£50.25\nBalance £349.75"
        let item = try await SharedTransaction.parse(booking)
        #expect(item.payee == "Seaside Inn")
        #expect(item.amount == 50.25)
        #expect(item.sourceCurrencyCode == "GBP")
        #expect(item.rawText.isEmpty)
    }

    @Test func oneLineScreenshotUsesBankParserWithoutSavingSource() async throws {
        let item = try await SharedTransaction.parse("Card ending 4321: $18.50 at Starbucks")
        #expect(item.cardHint == "4321")
        #expect(item.amount == 18.5)
        #expect(item.payee == "Starbucks")
        #expect(item.rawText.isEmpty)
    }

    @Test(arguments: ["  ", "Booking confirmed #1234", "Total points: 450", "Total: $12 or $23", "Total: pending ref 231", "Order confirmed\nTotal: pending", "Subtotal $12\nAmount paid: $0.00"])
    func refusesUnusableDocuments(_ text: String) async {
        await #expect(throws: SharedTransaction.Unreadable.self) {
            try await SharedTransaction.parse(text)
        }
    }

    @Test @MainActor func readsScreenshotTotal() async throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: CGSize(width: 900, height: 240), format: format).pngData { context in
            UIColor.white.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 900, height: 240))
            ("Order total: $42.50" as NSString).draw(at: CGPoint(x: 40, y: 60), withAttributes: [
                .font: UIFont.systemFont(ofSize: 64), .foregroundColor: UIColor.black,
            ])
        }
        let text = try await SharedTransaction.recognize(image)
        let parsed = try await SharedTransaction.parse(text)
        #expect(parsed.amount == 42.5)
        #expect(parsed.rawText.isEmpty)
    }

    @Test func refundTotalIsIncome() async throws {
        let refund = try await SharedTransaction.parse("Refund total: $20.00\nYour refund has been issued")
        #expect(refund.isIncome)
        #expect(refund.amount == 20)
    }

    @Test func bareTotalUsesDocumentCurrency() async throws {
        let order = try await SharedTransaction.parse("Subtotal €40.00\nShipping €2.50\nOrder total: 42.50")
        #expect(order.amount == 42.5)
        #expect(order.sourceCurrencyCode == "EUR")
    }

    @Test func cardReferenceDoesNotHideOrderTotal() async throws {
        let order = try await SharedTransaction.parse("Amount paid with Visa ending 1234\nSubtotal €40\nOrder total: $50.00")
        #expect(order.amount == 50)
        #expect(order.sourceCurrencyCode == nil)
    }

    @Test(arguments: ["£0", "£50.00 (Visa 1234)", "£50.00 on 17 Dec", "USD 50.00 (Visa 1234)", "50.00 on 17 Dec"])
    func invalidDepositDoesNotFallBackToFullPrice(_ deposit: String) async {
        await #expect(throws: SharedTransaction.Unreadable.self) {
            try await SharedTransaction.parse("Booking total: £400\nAmount paid: \(deposit)")
        }
    }

    @Test func unreadableMessageIsAvailableToShortcuts() {
        let error = SharedTransaction.Unreadable()
        #expect(error.errorDescription == String(localized: error.localizedStringResource))
    }

    @Test func invalidScreenshotCannotQueue() async {
        await #expect(throws: SharedTransaction.Unreadable.self) {
            try await SharedTransaction.recognize(Data("invalid".utf8))
        }
    }
}
