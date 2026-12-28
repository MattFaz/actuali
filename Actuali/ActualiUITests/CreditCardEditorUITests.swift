import XCTest

final class CreditCardEditorUITests: XCTestCase {
    /// Edit Card in an account's menu appears once the account is a tracked
    /// card, and opens on that card's saved settings rather than the defaults.
    @MainActor
    func testEditCardFromAccountMenuOpensSavedSettings() {
        let app = XCUIApplication()
        app.launchArguments = ["-loadDemoData", "-resetStatusFilterState"]
        app.launch()
        app.tabBars.buttons["Accounts"].tap()

        let options = app.buttons["accounts.optionsMenu"]
        XCTAssertTrue(options.waitForExistence(timeout: 10))
        options.tap()
        app.buttons["Credit Cards"].tap()

        // Credit accounts sort first, so the form starts on Apple Card.
        let add = app.buttons["Add Credit Card"]
        XCTAssertTrue(add.waitForExistence(timeout: 5))
        add.tap()
        let dayOfMonth = app.buttons["Day of Month"]
        XCTAssertTrue(dayOfMonth.waitForExistence(timeout: 5))
        XCTAssertFalse(dayOfMonth.isSelected)
        dayOfMonth.tap()
        app.buttons["Save"].tap()

        let card = app.staticTexts["Apple Card"].firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 10))
        app.navigationBars["Credit Cards"].buttons.firstMatch.tap()
        XCTAssertTrue(options.waitForExistence(timeout: 5))
        card.tap()

        let more = app.navigationBars.buttons["More"]
        XCTAssertTrue(more.waitForExistence(timeout: 10))
        more.tap()
        let editCard = app.buttons["Edit Card"]
        XCTAssertTrue(editCard.waitForExistence(timeout: 5))
        editCard.tap()

        XCTAssertTrue(app.navigationBars["Edit Card"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Apple Card"].exists)
        XCTAssertTrue(dayOfMonth.isSelected)
    }
}
