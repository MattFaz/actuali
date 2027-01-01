import XCTest

final class ReportMonthStartUITests: XCTestCase {
    @MainActor
    func testMonthStartOpensFromDisplaySettings() {
        let app = XCUIApplication()
        // Tabs saved on the simulator can leave Budget out of the tab bar.
        app.launchArguments = ["-loadDemoData", "-tabBarPages", "budget,accounts,reports"]
        app.launch()

        let more = app.tabBars.buttons["More"]
        XCTAssertTrue(more.waitForExistence(timeout: 10))
        more.tap()

        let display = app.buttons["Display"]
        XCTAssertTrue(display.waitForExistence(timeout: 5))
        display.tap()

        let monthStart = app.buttons["displaySettings.monthStart"]
        scrollUntilHittable(monthStart, in: app, maxSwipes: 4, velocity: .slow)
        XCTAssertTrue(monthStart.isHittable)
        monthStart.tap()

        XCTAssertTrue(app.navigationBars["Report Month Start"].waitForExistence(timeout: 5))

        // The adjustment choices are rows on the page, not a menu squeezed
        // beside its label.
        let next = app.buttons["Next Working Day"]
        XCTAssertTrue(next.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Previous Working Day"].exists)
        XCTAssertTrue(app.buttons["Keep Selected Day"].exists)
        next.tap()
        XCTAssertTrue(next.isSelected)

        // The budget can use the same start day, after a warning that other apps will differ.
        let follows = app.switches["monthStart.budgetFollows"]
        scrollUntilHittable(follows, in: app, maxSwipes: 4, velocity: .slow)
        XCTAssertEqual(follows.value as? String, "0")
        follows.switches.firstMatch.tap()
        let turnOn = app.alerts.buttons["Turn On"]
        XCTAssertTrue(turnOn.waitForExistence(timeout: 5))
        turnOn.tap()
        XCTAssertTrue(app.switches.matching(NSPredicate(format: "identifier == %@ AND value == %@", "monthStart.budgetFollows", "1"))
            .firstMatch.waitForExistence(timeout: 5))

        // The Budget tab then names the days its month covers.
        app.tabBars.buttons["Budget"].tap()
        // The system puts thin spaces around the dash.
        let month = app.buttons.matching(NSPredicate(format: "label MATCHES %@", ".+ [0-9]{4}, .+\\s–\\s.+")).firstMatch
        XCTAssertTrue(month.waitForExistence(timeout: 5))

        // So does the monthly review, which shows that month's goals.
        app.tabBars.buttons["Reports"].tap()
        let review = app.buttons["reports.monthlyReview"]
        XCTAssertTrue(review.waitForExistence(timeout: 10))
        review.tap()
        XCTAssertTrue(app.navigationBars["Monthly review"].waitForExistence(timeout: 5))
        XCTAssertTrue(month.waitForExistence(timeout: 5))
    }
}
