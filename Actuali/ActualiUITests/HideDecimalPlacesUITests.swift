import XCTest

/// The preference lives under Display → Amount Formatting and updates money
/// labels throughout the live app without changing the underlying cent values.
final class HideDecimalPlacesUITests: XCTestCase {
    /// SwiftUI toggle rows may expose a nested switch whose control must be
    /// tapped directly on some iOS versions.
    @MainActor
    private func tapSwitch(_ toggle: XCUIElement) {
        let control = toggle.switches.firstMatch
        (control.exists ? control : toggle).tap()
    }

    @MainActor
    func testPreferenceRemovesFractionalDigitsFromBudgetAmounts() {
        let app = XCUIApplication()
        // Pin the style: the budget check below looks for a Clean row label.
        // Masked balances have no digits, so they would pass it vacuously.
        app.launchArguments = ["-loadDemoData", "-budgetDisplayStyle", "clean",
                               "-hideBalances", "NO", "-initialTab", "4"]
        app.launch()

        let display = app.buttons["Display"]
        XCTAssertTrue(display.waitForExistence(timeout: 15))
        display.tap()

        let toggle = app.switches["displaySettings.hideDecimalPlaces"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 5),
                      "Hide Decimal Places toggle not found in Display")
        let decimalPlacesWasHidden = toggle.value as? String == "1"

        defer {
            app.tabBars.buttons["More"].tap()
            XCTAssertTrue(toggle.waitForExistence(timeout: 5))
            if (toggle.value as? String == "1") != decimalPlacesWasHidden {
                tapSwitch(toggle)
            }
        }

        if !decimalPlacesWasHidden {
            tapSwitch(toggle)
        }
        let enabled = NSPredicate(format: "value == '1'")
        expectation(for: enabled, evaluatedWith: toggle)
        waitForExpectations(timeout: 3)

        app.tabBars.buttons["Budget"].tap()
        XCTAssertTrue(app.buttons["Details for Groceries"].waitForExistence(timeout: 10))

        let decimalAmount = app.staticTexts.matching(
            NSPredicate(format: "label MATCHES '.*[0-9][.][0-9]{2}.*'")
        )
        XCTAssertEqual(decimalAmount.count, 0,
                       "Budget still exposed a two-digit fractional amount")
    }
}
