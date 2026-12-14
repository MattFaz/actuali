import XCTest

/// The Budget tab's magnifying glass opens the transaction list ready to type.
final class BudgetSearchUITests: XCTestCase {
    @MainActor func testSearchButtonOpensTransactionSearch() {
        let app = XCUIApplication()
        app.launchArguments = ["-loadDemoData", "-initialTab", "1"]
        app.launch()

        let search = app.buttons["budget.search"]
        XCTAssertTrue(search.waitForExistence(timeout: 10))
        search.tap()

        XCTAssertTrue(app.navigationBars["All Accounts"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.textFields["transactions.searchField"].waitForExistence(timeout: 5), "the search field is open")
    }
}
