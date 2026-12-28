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
    private func openReconcileSheet(in app: XCUIApplication) {
        // Reconcile sits in the toolbar's overflow menu.
        let moreButton = app.navigationBars.buttons["More"]
        XCTAssertTrue(moreButton.waitForExistence(timeout: 10))
        moreButton.tap()

        let reconcileButton = app.buttons["Reconcile"]
        XCTAssertTrue(reconcileButton.waitForExistence(timeout: 10))
        reconcileButton.tap()

        XCTAssertTrue(app.staticTexts["reconcile.bankBalanceHeading"].waitForExistence(timeout: 10))
        XCTAssertTrue(
            app.descendants(matching: .any)["reconcile.title"].waitForExistence(timeout: 5),
            "the reconciliation sheet should expose an accessible title"
        )
    }

    @MainActor
    private func reconcileAtCurrentBalance(in app: XCUIApplication) -> XCUIElement {
        openReconcileSheet(in: app)
        XCTAssertTrue(app.staticTexts["reconcile.inActual.label"].exists)
        XCTAssertTrue(app.staticTexts["reconcile.difference.label"].exists)

        let submit = app.buttons["reconcile.submit"]
        XCTAssertTrue(submit.waitForExistence(timeout: 10))
        expectation(for: NSPredicate(format: "isEnabled == true"), evaluatedWith: submit)
        waitForExpectations(timeout: 10)
        submit.tap()

        let allReconciled = app.descendants(matching: .any)["reconciliationBanner.allReconciled"].firstMatch
        XCTAssertTrue(allReconciled.waitForExistence(timeout: 10))
        return allReconciled
    }

    @MainActor
    func testReconcileOpensWithLoadedBalanceAndAutomaticKeypad() {
        let app = openChaseChecking()
        openReconcileSheet(in: app)

        let amount = app.textFields["reconcile.balance"]
        let sign = app.buttons["reconcile.sign"]
        let inActual = app.staticTexts["reconcile.inActual.value"]
        let difference = app.staticTexts["reconcile.difference.value"]

        XCTAssertTrue(amount.waitForExistence(timeout: 10))
        XCTAssertNotEqual(amount.value as? String, "0.00", "the cleared balance should load before the amount field appears")
        XCTAssertTrue(sign.waitForExistence(timeout: 5))
        XCTAssertTrue(inActual.exists)
        XCTAssertTrue(difference.exists)
        XCTAssertTrue(app.amountKeypad.waitForExistence(timeout: 5), "the amount field should autofocus after its balance loads")
    }

    @MainActor
    func testReconcileSignTogglesWithoutChangingAmount() {
        let app = openChaseChecking()
        openReconcileSheet(in: app)

        let sign = app.buttons["reconcile.sign"]
        let amount = app.textFields["reconcile.balance"]
        XCTAssertTrue(sign.waitForExistence(timeout: 10))
        XCTAssertTrue(amount.waitForExistence(timeout: 10))

        let originalSign = sign.value as? String
        let originalAmount = amount.value as? String
        let difference = app.staticTexts["reconcile.difference.value"]
        XCTAssertNotNil(originalSign)
        XCTAssertNotNil(originalAmount)
        XCTAssertTrue(difference.waitForExistence(timeout: 5))
        let originalDifference = difference.label

        sign.tap()
        XCTAssertNotEqual(sign.value as? String, originalSign)
        XCTAssertNotEqual(difference.label, originalDifference)
        XCTAssertEqual(amount.value as? String, originalAmount)

        sign.tap()
        XCTAssertEqual(sign.value as? String, originalSign)
        XCTAssertEqual(difference.label, originalDifference)
        XCTAssertEqual(amount.value as? String, originalAmount)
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

        // Submitting the prefilled cleared balance pins the banner above the register.
        _ = reconcileAtCurrentBalance(in: app)

        let lock = app.buttons["reconciliationBanner.lock"]
        let pinnedFrame = lock.frame
        app.swipeUp()
        XCTAssertEqual(lock.frame, pinnedFrame, "the banner should stay pinned while the register scrolls")
        // Tap by coordinate: on iOS 27 `isHittable` is false for this button
        // once a row is beneath the bar, though taps still land.
        lock.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()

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
    func testClearingAnotherTransactionUpdatesTheDifferenceAndAdjustmentRestoresMatch() {
        let app = openChaseChecking()
        let matched = reconcileAtCurrentBalance(in: app)
        let pending = app.buttons.matching(
            NSPredicate(format: "identifier BEGINSWITH 'transaction.status.' AND label == 'Uncleared'")
        ).firstMatch
        XCTAssertTrue(pending.waitForExistence(timeout: 10))
        pending.tap()

        let create = app.buttons["reconciliationBanner.create"]
        XCTAssertTrue(create.waitForExistence(timeout: 10))
        create.tap()
        XCTAssertTrue(matched.waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["reconciliationBanner.lock"].exists)
    }

    @MainActor
    func testMatchedReconciliationCanBeExitedWithoutLocking() {
        let app = openChaseChecking()
        let allReconciled = reconcileAtCurrentBalance(in: app)

        let exit = app.buttons["reconciliationBanner.exit"]
        XCTAssertTrue(exit.waitForExistence(timeout: 10))
        exit.tap()

        expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: allReconciled)
        waitForExpectations(timeout: 10)

        XCTAssertEqual(
            app.buttons.matching(
                NSPredicate(
                    format: "identifier BEGINSWITH 'transaction.status.' AND label == 'Reconciled'"
                )
            ).count,
            0,
            "exiting must not lock cleared transactions"
        )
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
