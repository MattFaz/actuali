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
        for _ in 0..<6 where !savedPage.isHittable {
            app.buttons["insights.page.trends"].swipeLeft()
        }
        XCTAssertTrue(savedPage.isHittable, "the Saved chip never came into view")
        savedPage.tap()
        XCTAssertTrue(app.staticTexts["No Saved Reports"].waitForExistence(timeout: 5))

        addReport(app, name: "Dining out")
        addReport(app, name: "Everything")
        let first = app.buttons["Options for Dining out"]
        let second = app.buttons["Options for Everything"]
        // Clear of the pinned bar, which floats over the page and takes the tap.
        for _ in 0..<4 where !(first.exists && first.frame.minY > savedPage.frame.maxY) {
            app.swipeDown()
        }
        first.tap()
        XCTAssertTrue(app.buttons["Move Down"].waitForExistence(timeout: 5), "the menu did not open")
        XCTAssertFalse(app.buttons["Move Up"].exists, "the first report can move up")
        app.buttons["Move Down"].tap()
        XCTAssertTrue(second.waitForExistence(timeout: 5))
        second.tap()
        XCTAssertTrue(app.buttons["Edit"].waitForExistence(timeout: 5), "the menu did not open")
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
        let confirm = app.alerts.buttons["Delete"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), "the delete was not confirmed first")
        // A tap while the alert is still animating in is dropped.
        for _ in 0..<3 where confirm.exists {
            confirm.tap()
            _ = confirm.waitForNonExistence(timeout: 2)
        }
        XCTAssertTrue(renamed.waitForNonExistence(timeout: 5), "the report was not deleted")
        XCTAssertTrue(first.waitForExistence(timeout: 5))
    }

    /// A chart picks a month on a tap or a sideways slide, and leaves an up or
    /// down swipe to the page.
    @MainActor
    func testAChartPicksMonthsWithoutHoldingThePage() {
        let app = XCUIApplication()
        app.launchArguments = ["-loadDemoData", "-reports.showInsights", "YES"]
        app.launch()
        app.tabBars.buttons["Reports"].tap()
        let savedPage = app.buttons["insights.page.saved"]
        XCTAssertTrue(savedPage.waitForExistence(timeout: 15), "Insights did not open")
        savedPage.tap()
        let empty = app.staticTexts["No Saved Reports"]
        if !empty.waitForExistence(timeout: 5) {
            savedPage.tap()
        }
        XCTAssertTrue(empty.waitForExistence(timeout: 5))
        XCTAssertLessThanOrEqual(savedPage.frame.maxX, app.frame.maxX, "the picked chip is cut off")

        app.buttons["insights.page.netWorth"].tap()
        let title = app.staticTexts["Assets"]
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        // The chart is hidden from accessibility; it ends just above this row.
        let chart = title.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0)).withOffset(CGVector(dx: 60, dy: -80))
        let months = app.staticTexts.matching(NSPredicate(format: "label MATCHES %@", "[A-Z][a-z]+ 20[0-9]{2}"))
        XCTAssertEqual(months.count, 0)
        chart.tap()
        XCTAssertTrue(months.firstMatch.waitForExistence(timeout: 3), "a tap did not pick a month")
        let tapped = months.firstMatch.label
        chart.press(forDuration: 0.05, thenDragTo: chart.withOffset(CGVector(dx: 180, dy: 0)))
        XCTAssertNotEqual(months.firstMatch.label, tapped, "a slide did not move the pick")

        let before = title.frame.minY
        chart.press(forDuration: 0.05, thenDragTo: chart.withOffset(CGVector(dx: 0, dy: -150)))
        XCTAssertLessThan(title.frame.minY, before - 50, "a swipe on the chart did not scroll the page")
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
