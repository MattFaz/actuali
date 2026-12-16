import XCTest

/// End-to-end coverage for the reconciliation button and the tappable
/// cleared-status dot (actios-8oe7): tapping a row's dot toggles cleared
/// without opening the edit sheet, and the account Reconcile flow locks
/// cleared transactions once the bank balance matches.
final class ReconciliationUITests: XCTestCase {
    @MainActor
    private func openChaseChecking() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-loadDemoData", "-resetStatusFilterState"]
        app.launch()

        app.tabBars.buttons["Accounts"].tap()
        let account = app.staticTexts["Chase Checking"].firstMatch
        XCTAssertTrue(account.waitForExistence(timeout: 10))
        account.tap()
        return app
    }

    @MainActor
    func testTappingDotTogglesClearedStatus() {
        let app = openChaseChecking()

        // Demo data leaves the newest transactions pending (uncleared).
        let uncleared = app.buttons.matching(
            NSPredicate(
                format: "identifier BEGINSWITH 'transaction.status.' AND label == 'Uncleared'"
            )
        )
        XCTAssertTrue(uncleared.firstMatch.waitForExistence(timeout: 10),
                      "demo data should include pending transactions")
        let before = uncleared.count

        uncleared.firstMatch.tap()

        // The dot flips in place instead of opening the edit sheet.
        let flipped = NSPredicate(format: "count == \(before - 1)")
        expectation(for: flipped, evaluatedWith: uncleared)
        waitForExpectations(timeout: 10)
        XCTAssertFalse(app.staticTexts["addTransaction.title"].exists,
                       "tapping the dot must not open the edit sheet")
    }

    @MainActor
    func testReconcileLocksClearedTransactions() {
        let app = openChaseChecking()

        // Wait for the pushed detail screen (rows + toolbar) to settle.
        let cleared = app.buttons.matching(
            NSPredicate(
                format: "identifier BEGINSWITH 'transaction.status.' AND label == 'Cleared'"
            )
        )
        XCTAssertTrue(cleared.firstMatch.waitForExistence(timeout: 10),
                      "demo data should include cleared transactions")
        XCTAssertEqual(app.buttons.matching(
            NSPredicate(
                format: "identifier BEGINSWITH 'transaction.status.' AND label == 'Reconciled'"
            )
        ).count, 0, "demo data starts with nothing reconciled")

        // Reconcile sits in the toolbar's overflow menu, so open that first.
        let moreButton = app.navigationBars.buttons["More"]
        XCTAssertTrue(moreButton.waitForExistence(timeout: 10))
        moreButton.tap()

        let reconcileButton = app.buttons["Reconcile"]
        XCTAssertTrue(reconcileButton.waitForExistence(timeout: 10))
        reconcileButton.tap()

        // The entry sheet prefills with the cleared balance. Submitting it
        // closes the sheet and leaves the reconciliation status above the register.
        XCTAssertTrue(app.staticTexts[
            "Enter the current balance of your bank account that you want to reconcile with:"
        ].waitForExistence(timeout: 10))
        let submit = app.buttons["reconcile.submit"]
        XCTAssertTrue(submit.waitForExistence(timeout: 10))
        submit.tap()

        let allReconciled = app.descendants(matching: .any)["reconciliationBanner.allReconciled"].firstMatch
        XCTAssertTrue(allReconciled.waitForExistence(timeout: 10))

        app.buttons["reconciliationBanner.lock"].tap()

        // Locking marks every cleared transaction reconciled (blue dot).
        let reconciled = app.buttons.matching(
            NSPredicate(
                format: "identifier BEGINSWITH 'transaction.status.' AND label == 'Reconciled'"
            )
        ).firstMatch
        XCTAssertTrue(reconciled.waitForExistence(timeout: 20),
                      "locking should mark cleared transactions as reconciled")
    }

    @MainActor
    func testTappingBalanceRevealsBreakdown() {
        let app = openChaseChecking()

        let balanceToggle = app.buttons["accountBalance.toggle"].firstMatch
        XCTAssertTrue(balanceToggle.waitForExistence(timeout: 10),
                      "On Budget account should expose the balance disclosure")
        let enabled = NSPredicate(format: "isEnabled == true")
        expectation(for: enabled, evaluatedWith: balanceToggle)
        waitForExpectations(timeout: 10)
        XCTAssertTrue(app.staticTexts["Cleared"].exists,
                      "cleared should be visible without expanding the balance")
        XCTAssertTrue(app.staticTexts["Uncleared"].exists,
                      "uncleared should be visible without expanding the balance")
        XCTAssertFalse(app.staticTexts["Reconciled"].exists,
                       "reconciled starts collapsed")

        balanceToggle.tap()

        // GH #134: the split appears in place, without starting reconciliation.
        XCTAssertTrue(app.staticTexts["Reconciled"].waitForExistence(timeout: 10))

        balanceToggle.tap()

        let collapsed = NSPredicate(format: "exists == false")
        expectation(for: collapsed, evaluatedWith: app.staticTexts["Reconciled"])
        waitForExpectations(timeout: 10)
    }
}
