import XCTest

final class AddTransactionControlUITests: XCTestCase {
    /// The launch argument stands in for the control's intent, which leaves
    /// this key set when it cold-starts the app.
    @MainActor
    func testRequestFromTheControlOpensAddTransactionOnLaunch() {
        let app = XCUIApplication()
        app.launchArguments = ["-loadDemoData", "-addTransactionControlRequested", "YES"]
        app.launch()

        XCTAssertTrue(app.buttons["addTransaction.payee"].waitForExistence(timeout: 20),
                      "the control's request did not open the transaction form")
    }
}
