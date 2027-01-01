import XCTest

/// The Message Import term lists save as they are edited (PR #1046).
final class MessageImportSettingsUITests: XCTestCase {
    @MainActor
    private func openMessageImport() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-loadDemoData", "-initialTab", "4"]
        app.launch()

        let automationSettings = app.buttons["Transactions & Automation"]
        XCTAssertTrue(automationSettings.waitForExistence(timeout: 10), "Settings row not found")
        automationSettings.tap()

        let messageImport = app.buttons["transactionAutomation.messageImport"]
        scrollTo(messageImport, in: app)
        messageImport.tap()
        XCTAssertTrue(app.navigationBars["Message Import"].waitForExistence(timeout: 5), "Message Import did not open")
        return app
    }

    /// Scroll a SwiftUI Form until an off-screen row can be tapped.
    @MainActor
    private func scrollTo(_ element: XCUIElement, in app: XCUIApplication) {
        var swipes = 0
        while !(element.exists && element.isHittable), swipes < 8 {
            app.swipeUp()
            swipes += 1
        }
        XCTAssertTrue(element.exists, "\(element) not found")
    }

    @MainActor
    func testExcludeTermsPersistAndReset() {
        var app = openMessageImport()
        // A previous run may have left the list edited.
        let reset = app.buttons["messageImport.exclude.reset"]
        scrollTo(reset, in: app)
        reset.tap()

        let field = app.textFields["messageImport.exclude.field"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("test promo\n")
        XCTAssertTrue(app.staticTexts["messageImport.exclude.row.test promo"].waitForExistence(timeout: 5))
        attachScreenshot(app)

        app = openMessageImport()
        let added = app.staticTexts["messageImport.exclude.row.test promo"]
        scrollTo(added, in: app)
        added.swipeLeft()
        app.buttons["Delete"].tap()
        XCTAssertTrue(added.waitForNonExistence(timeout: 5), "Deleted term is still listed")

        app = openMessageImport()
        scrollTo(app.buttons["messageImport.exclude.reset"], in: app)
        XCTAssertFalse(app.staticTexts["messageImport.exclude.row.test promo"].exists, "Deleted term came back")
    }

    @MainActor
    private func attachScreenshot(_ app: XCUIApplication) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.lifetime = .keepAlways
        add(shot)
    }
}
