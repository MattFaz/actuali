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
        let field = app.textFields["transactions.searchField"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        let focused = XCTNSPredicateExpectation(predicate: NSPredicate(format: "hasKeyboardFocus == true"), object: field)
        wait(for: [focused], timeout: 5)
        field.typeText("rent")
        XCTAssertEqual(field.value as? String, "rent")
    }
}
