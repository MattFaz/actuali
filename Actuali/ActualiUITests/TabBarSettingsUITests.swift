import XCTest

final class TabBarSettingsUITests: XCTestCase {
    @MainActor
    private func launch(_ arguments: [String]) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-loadDemoData"] + arguments
        app.launch()
        return app
    }

    /// The tabs from left to right, without the + that iOS 27 sets apart.
    @MainActor
    private func tabs(in app: XCUIApplication) -> [String] {
        let known = ["Budget", "Accounts", "Reports", "Bills", "Schedules", "More"]
        return app.tabBars.buttons.allElementsBoundByIndex
            .filter { known.contains($0.label) }
            .sorted { $0.frame.minX < $1.frame.minX }
            .map(\.label)
    }

    @MainActor
    private func assertTabs(_ expected: [String], in app: XCUIApplication, _ message: String) {
        for _ in 0..<20 where tabs(in: app) != expected {
            Thread.sleep(forTimeInterval: 0.25)
        }
        XCTAssertEqual(tabs(in: app), expected, message)
    }

    @MainActor
    private func openTabBarSettings(in app: XCUIApplication) {
        XCTAssertTrue(app.tabBars.buttons["More"].waitForExistence(timeout: 15))
        app.buttons["Display"].tap()
        let row = app.buttons["displaySettings.tabBar"]
        scrollUntilHittable(row, in: app)
        row.tap()
        XCTAssertTrue(app.navigationBars["Tab Bar"].waitForExistence(timeout: 5))
    }

    /// Edits go through the real settings screen and survive a relaunch, so
    /// this test puts the default tabs back when it is done.
    @MainActor
    func testChoosingPagesChangesTheTabBarAndSurvivesARelaunch() {
        addTeardownBlock { @MainActor in
            self.restoreDefaultTabs()
        }
        var app = launch(["-initialTab", "4"])
        openTabBarSettings(in: app)
        assertTabs(["Budget", "Accounts", "Reports", "More"], in: app, "the tabs changed without being asked to")

        app.buttons["tabBarSettings.add.bills"].tap()
        assertTabs(["Budget", "Accounts", "Reports", "Bills", "More"], in: app, "Bills did not join the tab bar")
        XCTAssertTrue(app.navigationBars["Tab Bar"].exists, "changing the tabs closed the settings screen")
        XCTAssertTrue(row("Bills", in: app).images["minus.circle.fill"].firstMatch.waitForExistence(timeout: 5),
                      "a page just added can't be removed again")
        XCTAssertFalse(app.buttons["tabBarSettings.add.schedules"].isEnabled, "a full tab bar still takes pages")

        remove("Reports", in: app)
        assertTabs(["Budget", "Accounts", "Bills", "More"], in: app, "Reports did not leave the tab bar")

        // Slow, and held inside the first row: List ignores a drop outside its rows.
        let top = row("Budget", in: app).coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.1))
        row("Bills", in: app).coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5))
            .press(forDuration: 0.6, thenDragTo: top, withVelocity: .slow, thenHoldForDuration: 0.6)
        assertTabs(["Bills", "Budget", "Accounts", "More"], in: app, "dragging Bills to the top did not move its tab")
        XCTAssertTrue(app.navigationBars["Tab Bar"].exists, "changing the tabs closed the settings screen")

        app.terminate()
        app = launch(["-initialTab", "4"])
        assertTabs(["Bills", "Budget", "Accounts", "More"], in: app, "the chosen tabs were not kept")
        app.tabBars.buttons["Bills"].tap()
        XCTAssertTrue(app.navigationBars["Bills"].waitForExistence(timeout: 5))
        XCTAssertTrue(quickAddButton(in: app).isHittable, "no Quick Add on Bills")
    }

    @MainActor
    private func row(_ page: String, in app: XCUIApplication) -> XCUIElement {
        app.cells.containing(.any, identifier: "tabBarSettings.shown.\(page.lowercased())").firstMatch
    }

    @MainActor
    private func remove(_ page: String, in app: XCUIApplication) {
        row(page, in: app).images["minus.circle.fill"].firstMatch.tap()
        let delete = app.buttons["Delete"].firstMatch
        XCTAssertTrue(delete.waitForExistence(timeout: 5))
        delete.tap()
    }

    /// Works from wherever the test stopped, so a failure doesn't leave its
    /// tabs behind for the next test.
    @MainActor
    private func restoreDefaultTabs() {
        let app = launch(["-initialTab", "4"])
        openTabBarSettings(in: app)
        if row("Bills", in: app).exists {
            remove("Bills", in: app)
        }
        let addReports = app.buttons["tabBarSettings.add.reports"]
        if addReports.waitForExistence(timeout: 2) {
            addReports.tap()
        }
        assertTabs(["Budget", "Accounts", "Reports", "More"], in: app, "could not put the default tabs back")
    }

    @MainActor
    func testPageLeftOutOpensFromMoreAndLeavesAgain() {
        let app = launch(["-tabBarPages", "budget,bills", "-initialTab", "4"])
        let accounts = app.buttons["settings.page.accounts"]
        XCTAssertTrue(accounts.waitForExistence(timeout: 15))
        assertTabs(["Budget", "Bills", "More"], in: app, "wrong tabs at launch")

        accounts.tap()
        assertTabs(["Budget", "Bills", "Accounts", "More"], in: app, "the open page has no tab")
        XCTAssertTrue(app.tabBars.buttons["Accounts"].isSelected)
        XCTAssertTrue(app.buttons["accounts.topBox"].waitForExistence(timeout: 10), "Accounts did not open")

        app.tabBars.buttons["Budget"].tap()
        assertTabs(["Budget", "Bills", "More"], in: app, "the page kept its tab after it was left")
        XCTAssertTrue(app.tabBars.buttons["Budget"].isSelected)
    }

    @MainActor
    func testPageLeftOutOfAFullBarBorrowsTheLastTab() {
        let app = launch(["-tabBarPages", "budget,accounts,bills,schedules", "-initialTab", "4"])
        let reports = app.buttons["settings.page.reports"]
        XCTAssertTrue(reports.waitForExistence(timeout: 15))

        reports.tap()
        assertTabs(["Budget", "Accounts", "Bills", "Reports", "More"], in: app, "Reports did not take the last place")
        XCTAssertTrue(app.buttons["quickAdd.button"].waitForExistence(timeout: 10),
                      "a full tab bar has no room for the +, so it should float")

        app.tabBars.buttons["Accounts"].tap()
        assertTabs(["Budget", "Accounts", "Bills", "Schedules", "More"], in: app, "Schedules did not get its place back")
        app.tabBars.buttons["Schedules"].tap()
        XCTAssertTrue(app.navigationBars["Scheduled Transactions"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["quickAdd.button"].isHittable, "no Quick Add on Schedules")
    }

    @MainActor
    func testWidgetLinkOpensAPageLeftOut() {
        let app = launch(["-tabBarPages", "bills,schedules"])
        assertTabs(["Bills", "Schedules", "More"], in: app, "wrong tabs at launch")
        XCTAssertTrue(app.tabBars.buttons["Bills"].isSelected, "a start page left out should give way to the first tab")

        app.open(URL(string: "actuali://accounts")!)
        assertTabs(["Bills", "Schedules", "Accounts", "More"], in: app, "the link did not open Accounts")
        XCTAssertTrue(app.tabBars.buttons["Accounts"].isSelected)
    }
}
