import Foundation
import Testing
@testable import Actuali

struct PurchaseDetailsSectionTests {
    @Test(arguments: [
        (#"{"v":1,"charge_minor":500,"orders":[]}"#, -1000, 500, true),
        (#"{"v":1,"charge_minor":-700,"orders":[]}"#, 1000, 700, false),
        (#"{"v":1,"orders":[]}"#, -1000, 1000, false),
        (#"{"v":1,"orders":[]}"#, 1000, 1000, true),
    ])
    func chargeRow(json: String, transactionAmount: Int, amount: Int, isRefund: Bool) throws {
        let details = try #require(PurchaseNote(PurchaseDetailsTests.block(json)).details)
        let row = PurchaseDetailsSection.chargeRow(details, transactionAmount: transactionAmount)
        #expect(row.amount == amount)
        #expect(row.isRefund == isRefund)
    }

    @Test func merchantCannotHideOrderHost() throws {
        let url = try #require(PurchaseDetails.httpsURL("https://other.example/orders/1"))
        #expect(PurchaseDetailsSection.linkLabel(for: url, merchant: "Amazon") == "Amazon (other.example)")
        #expect(PurchaseDetailsSection.linkLabel(for: url, merchant: nil) == "other.example")
    }

    @Test func orderLinksDropRepeatsAndUnsafeURLs() throws {
        let json = #"{"v":1,"orders":[{"url":"https://shop.example/o/1","items":[{"title":"A"}]},{"url":"https://shop.example/o/1","items":[{"title":"A"}]},{"url":"http://shop.example/o/2","items":[{"title":"A"}]},{"url":"https://shop.example/o/3","items":[{"title":"A"}]}]}"#
        let details = try #require(PurchaseNote(PurchaseDetailsTests.block(json)).details)
        #expect(PurchaseDetailsSection.orderLinks(details).map(\.absoluteString)
            == ["https://shop.example/o/1", "https://shop.example/o/3"])
    }
}
