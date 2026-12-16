import XCTest

private extension XCUIApplication {
    var keypadAmountField: XCUIElement {
        descendants(matching: .any)["amountInputField"]
    }

    func keypadKey(_ suffix: String) -> XCUIElement {
        amountKeypad.descendants(matching: .any)["amountKeypad.key.\(suffix)"]
    }
}

final class AmountKeypadUITests: XCTestCase {
    @MainActor
    private func launchAddTab(calculatorKeypad: Bool) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = [
            "-loadDemoData",
            "-initialTab", "2",
            "-AppleLanguages", "(en)",
            "-AppleLocale", "en_US",
            "-conventionalAmountEntry", "NO",
            "-useCalculatorKeypad", calculatorKeypad ? "YES" : "NO",
        ]
        app.launch()
        return app
    }

    @MainActor
    func testCompactKeypadSupportsArithmeticAndDone() {
        let app = launchAddTab(calculatorKeypad: false)
        let amount = app.keypadAmountField

        XCTAssertTrue(amount.waitForExistence(timeout: 10), "amount field not found")
        amount.tap()
        XCTAssertTrue(app.amountKeypad.waitForExistence(timeout: 5), "compact keypad did not appear")
        XCTAssertTrue(app.keypadKey("0").waitForExistence(timeout: 5), "compact keypad should show digits")
        XCTAssertFalse(app.keypadKey("00").exists, "00 belongs only to the calculator keypad")

        amount.typeText("12")
        let multiply = app.buttons["Multiply"]
        XCTAssertTrue(multiply.waitForExistence(timeout: 5), "compact keypad accessory is missing Multiply")
        multiply.tap()
        amount.typeText("3")

        let expression = NSPredicate(format: "value CONTAINS '×'")
        expectation(for: expression, evaluatedWith: amount)
        waitForExpectations(timeout: 5)

        let done = app.buttons["Done"]
        XCTAssertTrue(done.waitForExistence(timeout: 5), "compact keypad needs a Done action")
        done.tap()
        XCTAssertTrue(app.amountKeypad.waitForNonExistence(timeout: 5), "Done did not dismiss the keypad")
    }

    @MainActor
    func testCalculatorKeypadSupportsCentsAndSign() {
        let app = launchAddTab(calculatorKeypad: true)
        let amount = app.keypadAmountField

        XCTAssertTrue(amount.waitForExistence(timeout: 10), "amount field not found")
        amount.tap()
        XCTAssertTrue(app.amountKeypad.waitForExistence(timeout: 5), "calculator keypad did not appear")
        XCTAssertTrue(app.keypadKey("00").waitForExistence(timeout: 5), "calculator keypad should show 00")
        XCTAssertTrue(app.keypadKey("sign").waitForExistence(timeout: 5), "calculator keypad should show the sign key")
        XCTAssertTrue(app.keypadKey("paste").exists, "calculator keypad should show Paste above Done")

        let direction = app.buttons["addTransaction.sign"]
        XCTAssertEqual(direction.value as? String, "Outflow")
        app.keypadKey("5").tap()
        XCTAssertEqual(amount.value as? String, "0.05", "calculator digits should shift into cents")
        app.keypadKey("sign").tap()
        XCTAssertEqual(direction.value as? String, "Inflow", "sign key should change transaction direction")

        app.buttons["Done"].tap()
        XCTAssertTrue(app.amountKeypad.waitForNonExistence(timeout: 5))
    }
}
