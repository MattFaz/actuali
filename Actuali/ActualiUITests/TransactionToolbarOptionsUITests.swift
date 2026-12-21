import XCTest

final class TransactionToolbarOptionsUITests: XCTestCase {
    @MainActor
    func testOptionsExposeAndUpdateTheirSelectedState() {
        let app = XCUIApplication()
        app.launchArguments = [
            "-loadDemoData",
            "-transactionDisplayMode", "flat",
        ]
        app.launch()

        app.tabBars.buttons["Accounts"].tap()
        let allAccounts = app.staticTexts["All Accounts"].firstMatch
        XCTAssertTrue(allAccounts.waitForExistence(timeout: 10))
        allAccounts.tap()

        let moreButton = app.navigationBars.buttons["More"]
        XCTAssertTrue(moreButton.waitForExistence(timeout: 10))
        let groupByDate = app.buttons["Group by Date"]

        moreButton.tap()
        XCTAssertTrue(groupByDate.waitForExistence(timeout: 5))
        XCTAssertFalse(groupByDate.isSelected)

        groupByDate.tap()
        moreButton.tap()
        XCTAssertTrue(groupByDate.isSelected)
        groupByDate.tap()
    }

    /// Beside a long account name, iOS drops toolbar items that don't fit:
    /// an earlier layout lost the menu, and Reconcile with it, on Chase Checking.
    @MainActor
    func testAccountMenuSurvivesALongAccountName() {
        let app = XCUIApplication()
        app.launchArguments = ["-loadDemoData", "-accentColor", "teal"]
        app.launch()

        app.tabBars.buttons["Accounts"].tap()
        let account = app.staticTexts["Chase Checking"].firstMatch
        XCTAssertTrue(account.waitForExistence(timeout: 10))
        account.tap()

        let moreButton = app.navigationBars.buttons["More"]
        XCTAssertTrue(moreButton.waitForExistence(timeout: 10), "account menu dropped from the bar")
        XCTAssertFalse(app.navigationBars.buttons["Add Transaction"].exists)
        XCTAssertTrue(app.buttons["quickAdd.button"].isHittable)
        moreButton.tap()
        XCTAssertTrue(app.buttons["Reconcile"].waitForExistence(timeout: 5))
    }
}
