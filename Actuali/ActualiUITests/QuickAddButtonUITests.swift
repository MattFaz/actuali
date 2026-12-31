import XCTest

/// The round + that replaced the Add tab (#350): it opens the entry form as a
/// sheet (on an account's own screen, for that account). On iOS 27 it sits
/// beside a phone's tab bar; before that it floats over Budget, Accounts,
/// Reports and the transaction screens.
final class QuickAddButtonUITests: XCTestCase {
    @MainActor
    private func launch(initialTab: Int, arguments: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-loadDemoData", "-initialTab", String(initialTab)] + arguments
        app.launch()
        return app
    }

    @MainActor
    func testDescribeStaysOnLeadingSideDuringSplit() {
        let app = launch(initialTab: 0, arguments: ["-llm.enabled", "YES"])
        openAddTransactionSheet(in: app)
        let describe = app.buttons["addTransaction.describe"]
        XCTAssertTrue(describe.waitForExistence(timeout: 10))
        XCTAssertLessThan(describe.frame.midX, app.windows.firstMatch.frame.midX)
        app.buttons["Split into multiple categories"].tap()
        let line = app.buttons["addTransaction.splitLine.category"].firstMatch
        XCTAssertTrue(line.waitForExistence(timeout: 5))
        describe.tap()
        XCTAssertTrue(app.alerts.buttons["Replace Split"].waitForExistence(timeout: 5))
        app.alerts.buttons["Cancel"].tap()
        XCTAssertTrue(line.exists)
    }

    @MainActor
    func testButtonShowsOnEveryTabBesideTheTabBar() {
        let app = launch(initialTab: 0)
        let addButton = quickAddButton(in: app)

        for tab in ["Accounts", "Budget", "Reports"] {
            app.tabBars.buttons[tab].tap()
            XCTAssertTrue(addButton.waitForExistence(timeout: 10), "no Quick Add button on \(tab)")
        }

        app.tabBars.buttons["More"].tap()
        if quickAddIsInTabBar(in: app) {
            XCTAssertTrue(addButton.waitForExistence(timeout: 10), "no Quick Add button on More")
            let more = app.tabBars.buttons["More"].frame
            XCTAssertGreaterThanOrEqual(addButton.frame.minX, more.maxX, "the button isn't right of the tabs")
            XCTAssertEqual(addButton.frame.midY, more.midY, accuracy: 10, "the button isn't level with the tabs")
        } else {
            XCTAssertTrue(addButton.waitForNonExistence(timeout: 10), "Quick Add button showing on More")
        }
    }

    @MainActor
    func testTappingTheButtonOpensTheFormWithTheAmountFocused() {
        let app = launch(initialTab: 0, arguments: [
            "-llm.enabled", "NO", "-llm.provider", "openAICompatible",
            "-llm.custom.baseURL", "https://example.invalid/v1", "-llm.model.openAICompatible", "test-model",
        ])

        openAddTransactionSheet(in: app)
        XCTAssertTrue(app.buttons["addTransaction.payee"].waitForExistence(timeout: 10),
                      "the sheet should show the transaction form")
        XCTAssertTrue(app.amountKeypad.waitForExistence(timeout: 10),
                      "the amount should be focused, with the keypad up")
        XCTAssertFalse(app.buttons["addTransaction.describe"].exists)
        XCTAssertFalse(app.buttons["addTransaction.importFromPhotos"].exists)

        let amountField = app.textFields.matching(
            NSPredicate(format: "placeholderValue == '0.00'")
        ).firstMatch
        app.keys["5"].tap()
        XCTAssertEqual(amountField.value as? String, "0.05",
                       "keypad input did not land in the amount field")
    }

    @MainActor
    func testOnAnAccountTheButtonOpensTheFormForThatAccount() {
        let app = launch(initialTab: 0, arguments: [
            "-llm.enabled", "YES", "-llm.provider", "openAICompatible",
            "-llm.custom.baseURL", "https://example.invalid/v1", "-llm.model.openAICompatible", "test-model",
        ])

        // Demo data sets no default account, so a form that ignored the screen
        // would open on the first open account, Chase Checking.
        let accountRow = app.buttons.matching(
            NSPredicate(format: "label CONTAINS 'Ally Savings'")
        ).firstMatch
        XCTAssertTrue(accountRow.waitForExistence(timeout: 10), "Ally Savings row not found")
        accountRow.tap()

        openAddTransactionSheet(in: app)
        let account = app.buttons["addTransaction.account"]
        XCTAssertTrue(account.waitForExistence(timeout: 10), "the form has no account row")
        XCTAssertTrue(account.label.contains("Ally Savings"),
                      "the form should open on the account Quick Add was tapped in, not \(account.label)")
        XCTAssertTrue(app.buttons["addTransaction.importFromPhotos"].waitForExistence(timeout: 10),
                      "the form for an account doesn't offer Add from Photos")

        // The + is a tab on iOS 27, but it must not act like one.
        app.buttons["addTransaction.close"].tap()
        XCTAssertTrue(account.waitForNonExistence(timeout: 10), "the form did not close")
        XCTAssertTrue(app.buttons["Accounts"].firstMatch.isSelected, "adding left the Accounts tab")
        XCTAssertTrue(app.navigationBars["Ally Savings"].exists, "adding left the account's screen")

        openAddTransactionSheet(in: app)
        XCTAssertTrue(account.waitForExistence(timeout: 10), "the form has no account row")
        XCTAssertTrue(account.label.contains("Ally Savings"),
                      "the second time the form should open on the same account, not \(account.label)")
        app.buttons["addTransaction.close"].tap()
        XCTAssertTrue(account.waitForNonExistence(timeout: 10), "the form did not close")

        // The account's screen is still open behind Budget, but not showing.
        app.buttons["Budget"].firstMatch.tap()
        openAddTransactionSheet(in: app)
        XCTAssertTrue(account.waitForExistence(timeout: 10), "the form has no account row")
        XCTAssertTrue(account.label.contains("Chase Checking"),
                      "on Budget the form should open on the default account, not \(account.label)")
    }

    /// Command-N opens the same form from a hardware keyboard (#350).
    @MainActor
    func testCommandNOpensTheForm() {
        let app = launch(initialTab: 0)
        XCTAssertTrue(app.buttons["accounts.topBox"].waitForExistence(timeout: 20), "Accounts did not open")

        app.typeKey("n", modifierFlags: .command)
        XCTAssertTrue(app.buttons["addTransaction.close"].waitForExistence(timeout: 10),
                      "Command-N did not open the add sheet")
    }

    /// Command-N under an open sheet must leave that sheet alone: presenting
    /// the add form from the root replaced it, dropping whatever was typed
    /// there (an edit to a transaction, a new account).
    @MainActor
    func testCommandNLeavesAnOpenSheetAlone() {
        let app = launch(initialTab: 0)

        let addAccount = app.navigationBars.buttons["Add Account"]
        XCTAssertTrue(addAccount.waitForExistence(timeout: 20), "Add Account button not found")
        addAccount.tap()
        let sheet = app.navigationBars["Add Account"]
        XCTAssertTrue(sheet.waitForExistence(timeout: 10), "Add Account sheet did not open")

        app.typeKey("n", modifierFlags: .command)
        XCTAssertFalse(app.buttons["addTransaction.close"].waitForExistence(timeout: 3),
                       "Command-N opened the add form over the open sheet")
        XCTAssertTrue(sheet.exists, "Command-N closed the open sheet")
    }

    /// A swipe down must close the form. Before the pull-to-refresh action
    /// moved above the sheets, the form inherited it and the swipe synced the
    /// account instead.
    @MainActor
    func testSwipingTheFormDownClosesItOnAnAccountScreen() {
        let app = launch(initialTab: 0)

        let accountRow = app.buttons.matching(
            NSPredicate(format: "label CONTAINS 'Chase Checking'")
        ).firstMatch
        XCTAssertTrue(accountRow.waitForExistence(timeout: 10), "Chase Checking row not found")
        accountRow.tap()

        openAddTransactionSheet(in: app)
        app.buttons["Done"].firstMatch.tap()
        XCTAssertTrue(app.amountKeypad.waitForNonExistence(timeout: 5), "the keypad stayed up")

        dragSheetContentDown(from: app.buttons["addTransaction.category"], in: app)
        XCTAssertTrue(app.buttons["addTransaction.close"].waitForNonExistence(timeout: 10),
                      "the swipe refreshed the account instead of closing the form")
    }

    /// The Accounts list is pull-to-refresh too, and its sheets had the same
    /// problem.
    @MainActor
    func testSwipingASheetDownClosesItOnTheAccountsList() {
        let app = launch(initialTab: 0)

        let addAccount = app.navigationBars.buttons["Add Account"]
        XCTAssertTrue(addAccount.waitForExistence(timeout: 20), "Add Account button not found")
        addAccount.tap()
        let sheet = app.navigationBars["Add Account"]
        XCTAssertTrue(sheet.waitForExistence(timeout: 10), "Add Account sheet did not open")

        let firstRow = app.cells.firstMatch
        XCTAssertTrue(firstRow.waitForExistence(timeout: 10), "the Add Account sheet has no rows")
        dragSheetContentDown(from: firstRow, in: app)
        XCTAssertTrue(sheet.waitForNonExistence(timeout: 10),
                      "the swipe refreshed the list instead of closing the sheet")
    }

    /// A drag that starts on the sheet's scrolling content, not on its bar: a
    /// drag on the bar closes a sheet whether or not its content refreshes.
    @MainActor
    private func dragSheetContentDown(from element: XCUIElement, in app: XCUIApplication) {
        let start = element.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.95))
        start.press(forDuration: 0.1, thenDragTo: end, withVelocity: .default, thenHoldForDuration: 0.1)
    }

    @MainActor
    func testButtonShowsOnAllAccountsUntilTransactionsAreBeingSelected() {
        let app = launch(initialTab: 0)

        let allAccounts = app.buttons["accounts.topBox"]
        XCTAssertTrue(allAccounts.waitForExistence(timeout: 20), "Accounts did not open")
        allAccounts.tap()
        XCTAssertTrue(app.navigationBars["All Accounts"].waitForExistence(timeout: 10), "All Accounts did not open")
        XCTAssertTrue(quickAddButton(in: app).waitForExistence(timeout: 10),
                      "no Quick Add button on All Accounts")

        app.buttons["transactions.selectionMode"].tap()
        XCTAssertTrue(quickAddButton(in: app).waitForNonExistence(timeout: 10),
                      "the button stays up while transactions are being selected")
    }

    @MainActor
    func testLegacyOffPreferenceDoesNotHideQuickAdd() {
        let app = XCUIApplication()
        app.launchArguments = ["-loadDemoData", "-initialTab", "0", "-showsQuickAddButton", "NO"]
        app.launch()

        XCTAssertTrue(app.buttons["accounts.topBox"].waitForExistence(timeout: 20), "Accounts did not open")
        XCTAssertTrue(quickAddButton(in: app).waitForExistence(timeout: 10),
                      "the old Display preference hid Quick Add")
    }
}
