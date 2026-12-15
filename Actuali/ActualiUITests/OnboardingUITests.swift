import XCTest

final class OnboardingUITests: XCTestCase {
    /// With no budget open the tabs had nothing to show; onboarding takes
    /// their place and leads to the server sign-in or the demo.
    @MainActor
    func testOnboardingLeadsToSignInAndTheDemoOpensTheTabs() {
        let app = XCUIApplication()
        app.launchArguments = ["-currentBudgetId", ""]
        app.launch()

        let continueButton = app.buttons["onboarding.continue"]
        XCTAssertTrue(continueButton.waitForExistence(timeout: 10))
        XCTAssertFalse(app.tabBars.firstMatch.exists, "no tabs without a budget")
        continueButton.tap()

        let connectServer = app.buttons["onboarding.connectServer"]
        XCTAssertTrue(connectServer.waitForExistence(timeout: 5))
        connectServer.tap()
        XCTAssertTrue(app.textFields["onboarding.address"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["onboarding.connect"].exists)
        app.navigationBars.buttons.firstMatch.tap()

        // iOS 18 joins the two Text identifiers in the disclosure label.
        let tryDemo = app.buttons.matching(
            NSPredicate(format: "identifier BEGINSWITH 'onboarding.tryDemo'")
        ).firstMatch
        XCTAssertTrue(tryDemo.waitForExistence(timeout: 5))
        tryDemo.tap()
        let envelope = app.buttons["onboarding.demo.envelope"]
        XCTAssertTrue(envelope.waitForExistence(timeout: 5))
        envelope.tap()

        XCTAssertTrue(app.tabBars.buttons["Budget"].waitForExistence(timeout: 20))
        XCTAssertFalse(continueButton.exists)
    }

    @MainActor
    func testCancellingNewBudgetKeepsTheServerList() {
        let app = XCUIApplication()
        app.launchArguments = [
            "-connectedServerSettings", "-budgetSelectionFixture", "-currentBudgetId", "",
        ]
        app.launch()

        let create = app.buttons["budgetSelection.create"]
        XCTAssertTrue(create.waitForExistence(timeout: 10))
        create.tap()
        let alert = app.alerts["New Budget"]
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        alert.textFields.firstMatch.tap()
        alert.textFields.firstMatch.typeText("Draft")
        alert.buttons["Cancel"].tap()
        XCTAssertTrue(alert.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.buttons["onboarding.budget.debug-encrypted-budget"].exists)
    }

    @MainActor
    func testCanRepairConnectionBeforeOpeningABudget() {
        let app = XCUIApplication()
        app.launchArguments = [
            "-connectedServerSettings", "-budgetSelectionFixture", "-currentBudgetId", "",
        ]
        app.launch()

        let connection = app.buttons["onboarding.connection"]
        XCTAssertTrue(connection.waitForExistence(timeout: 10))
        connection.tap()
        XCTAssertTrue(app.buttons["Edit"].waitForExistence(timeout: 5))
        app.buttons["connection.customHeaders"].tap()
        XCTAssertTrue(app.navigationBars["Custom HTTP Headers"].waitForExistence(timeout: 5))
    }

    /// Disconnecting with no budget open leaves nothing to show but
    /// onboarding, back at its start.
    @MainActor
    func testDisconnectReturnsToTheWelcomeScreen() {
        let app = XCUIApplication()
        app.launchArguments = [
            "-connectedServerSettings", "-budgetSelectionFixture", "-currentBudgetId", "",
        ]
        app.launch()

        let disconnect = app.buttons["onboarding.disconnect"]
        XCTAssertTrue(disconnect.waitForExistence(timeout: 10))
        disconnect.tap()
        let confirm = app.buttons["Disconnect & Remove Data"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.tap()

        XCTAssertTrue(app.buttons["onboarding.continue"].waitForExistence(timeout: 10))
        XCTAssertFalse(disconnect.exists)
        XCTAssertFalse(app.tabBars.firstMatch.exists)
    }

    /// Picking an encrypted budget has to ask for its password; an earlier
    /// version of the post-connect budget prompt dropped that sheet, leaving
    /// no way to unlock the budget.
    @MainActor
    func testPickingAnEncryptedBudgetAsksForItsPassword() {
        let app = XCUIApplication()
        app.launchArguments = [
            "-connectedServerSettings", "-budgetSelectionFixture", "-currentBudgetId", "",
        ]
        app.launch()

        let encrypted = app.buttons["onboarding.budget.debug-encrypted-budget"]
        XCTAssertTrue(encrypted.waitForExistence(timeout: 10),
                      "signed in with no budget open should list the server's budgets")
        XCTAssertTrue(app.buttons["onboarding.disconnect"].exists)
        encrypted.tap()

        XCTAssertTrue(app.navigationBars["Unlock Budget"].waitForExistence(timeout: 5),
                      "an encrypted budget should ask for its password")
        XCTAssertTrue(app.secureTextFields["Encryption password"].exists)
    }
}
