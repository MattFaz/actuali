import XCTest

final class ServerConnectionEditingUITests: XCTestCase {
    @MainActor
    func testConnectedServerURLsCanBeEditedWithoutDisconnecting() {
        let app = XCUIApplication()
        app.launchArguments = [
            "-loadDemoData", "-connectedServerSettings", "-initialTab", "4",
        ]
        app.launch()

        let connectionData = app.buttons["Connection & Data"]
        XCTAssertTrue(connectionData.waitForExistence(timeout: 10))
        connectionData.tap()

        let edit = app.buttons["Edit"]
        XCTAssertTrue(edit.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Connected"].exists)
        edit.tap()

        let fallback = app.textFields["Fallback Server URL"]
        XCTAssertTrue(fallback.waitForExistence(timeout: 5))
        // The demo budget's sections are still settling, which can take
        // focus mid-word; replaceText retypes until the value holds.
        replaceText("fallback.example.com", in: fallback)

        app.buttons["Save"].tap()

        XCTAssertTrue(edit.waitForExistence(timeout: 5))
        let savedFallback = app.descendants(matching: .any).matching(
            NSPredicate(format: "label CONTAINS %@", "https://fallback.example.com")
        ).firstMatch
        XCTAssertTrue(savedFallback.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Connected"].exists)
        XCTAssertTrue(app.buttons["Disconnect"].exists)

        // Certificate rotation must be available before the first failed sync.
        let certificate = app.buttons["connection.clientCertificate"]
        XCTAssertTrue(certificate.waitForExistence(timeout: 5))
        certificate.tap()
        XCTAssertTrue(app.navigationBars["Client certificate"].waitForExistence(timeout: 5))
    }
}
