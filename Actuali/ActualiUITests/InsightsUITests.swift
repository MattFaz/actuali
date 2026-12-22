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

    /// A report can be added, reordered, renamed and deleted from the Saved tab.
    @MainActor
    func testSavedReportsCanBeAddedMovedEditedAndDeleted() {
        let app = XCUIApplication()
        app.launchArguments = ["-loadDemoData", "-initialTab", "3", "-reports.showInsights", "YES"]
        app.launch()
        app.tabBars.buttons["Reports"].tap()
        let savedPage = app.buttons["insights.page.saved"]
        XCTAssertTrue(savedPage.waitForExistence(timeout: 15), "Insights did not open")
        while !savedPage.isHittable {
            app.buttons["insights.page.trends"].swipeLeft()
        }
        savedPage.tap()
        XCTAssertTrue(app.staticTexts["No Saved Reports"].waitForExistence(timeout: 5))

        addReport(app, name: "Dining out")
        addReport(app, name: "Everything")
        let first = app.buttons["Options for Dining out"]
        let second = app.buttons["Options for Everything"]
        for _ in 0..<4 where !(first.exists && first.isHittable) {
            app.swipeDown()
        }
        first.tap()
        XCTAssertFalse(app.buttons["Move Up"].exists, "the first report can move up")
        app.buttons["Move Down"].tap()
        XCTAssertTrue(second.waitForExistence(timeout: 5))
        second.tap()
        XCTAssertFalse(app.buttons["Move Up"].exists, "the report did not move")

        app.buttons["Edit"].tap()
        let name = app.textFields["savedReport.name"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap()
        name.typeText(" else")
        app.buttons["savedReport.save"].tap()
        let renamed = app.buttons["Options for Everything else"]
        XCTAssertTrue(renamed.waitForExistence(timeout: 5), "the new name was not saved")

        renamed.tap()
        app.buttons["Delete"].tap()
        app.alerts.buttons["Delete"].tap()
        XCTAssertTrue(renamed.waitForNonExistence(timeout: 5), "the report was not deleted")
        XCTAssertTrue(first.waitForExistence(timeout: 5))
    }

    @MainActor
    private func addReport(_ app: XCUIApplication, name: String) {
        let add = app.buttons["insights.saved.add"]
        // Clear of the tab bar, which floats over the page and takes the tap.
        let tabBar = app.tabBars.firstMatch
        for _ in 0..<8 where !(add.exists && add.frame.maxY < tabBar.frame.minY) {
            app.swipeUp()
        }
        add.tap()
        let field = app.textFields["savedReport.name"]
        XCTAssertTrue(field.waitForExistence(timeout: 5), "the editor did not open")
        field.tap()
        field.typeText(name)
        app.buttons["savedReport.save"].tap()
        XCTAssertTrue(field.waitForNonExistence(timeout: 5), "the report was not saved")
    }
}
