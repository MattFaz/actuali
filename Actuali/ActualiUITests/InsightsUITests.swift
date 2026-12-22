import XCTest

final class InsightsUITests: XCTestCase {
    /// Covering from Insights writes to this month even when the Budget tab was
    /// left on another one, isn't offered again once made (a second tap would
    /// move the money twice), and leaves the Budget tab on its own month.
    @MainActor
    func testCoverFromInsightsWhileTheBudgetTabIsOnAnotherMonth() {
        let app = XCUIApplication()
        // As an argument, so later suites still open on the dashboards.
        app.launchArguments = ["-loadDemoData", "-budgetDisplayStyle", "clean", "-hideZeroBudgetCategories", "NO",
                               "-initialTab", "1", "-reports.showInsights", "YES"]
        app.launch()

        XCTAssertTrue(app.buttons["Details for Groceries"].firstMatch.waitForExistence(timeout: 15),
                      "budget table did not load")
        setBudget(app, category: "Rent", centsKeystrokes: "100")
        let monthStepper = app.buttons["budget.monthStepper"]
        let thisMonth = monthStepper.label
        monthStepper.tap()
        let previousYear = app.buttons["budget.monthPicker.previousYear"]
        XCTAssertTrue(previousYear.waitForExistence(timeout: 5), "month picker did not open")
        previousYear.tap()
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'budget.monthPicker.month.'")).firstMatch.tap()
        let otherMonth = monthStepper.label
        XCTAssertNotEqual(otherMonth, thisMonth)

        app.tabBars.buttons["Reports"].tap()
        XCTAssertTrue(app.buttons["insights.page.overview"].waitForExistence(timeout: 15), "Insights did not open")
        let cover = app.buttons["insights.cover"].firstMatch
        for _ in 0..<6 where !(cover.exists && cover.isHittable) {
            app.swipeUp()
        }
        cover.tap()
        let sheet = app.navigationBars["Cover Overspending"]
        XCTAssertTrue(sheet.waitForExistence(timeout: 5), "Cover did not open the move-money sheet")
        app.buttons["Move"].firstMatch.tap()
        XCTAssertTrue(sheet.waitForNonExistence(timeout: 10), "the cover did not save")
        XCTAssertTrue(cover.waitForNonExistence(timeout: 10), "a cover already made is still offered")

        app.tabBars.buttons["Budget"].tap()
        XCTAssertEqual(monthStepper.label, otherMonth)
        monthStepper.tap()
        app.buttons["budget.monthPicker.nextYear"].tap()
        app.buttons[thisMonth].firstMatch.tap()
        XCTAssertTrue(app.buttons["Details for Rent"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Cover overspending for Rent"].exists, "the cover did not land in this month")
    }
}
