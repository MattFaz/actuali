import XCTest

final class UncategorizedTransactionsUITests: XCTestCase {
    @MainActor
    func testSelectAllAndDeselectAllUpdateVisibleRows() {
        let app = openUncategorizedTransactions()
        app.buttons["uncategorized.selectionMode"].tap()

        let row = uncategorizedRows(app).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        let id = row.identifier.replacingOccurrences(
            of: "uncategorized.transactionRow.",
            with: ""
        )
        let indicator = app.descendants(matching: .any)["transaction.select.\(id)"]
        XCTAssertTrue(indicator.waitForExistence(timeout: 5))
        XCTAssertEqual(indicator.label, "Not selected")

        let selectAll = app.buttons["transactionBulkBar.selectAll"]
        XCTAssertTrue(selectAll.waitForExistence(timeout: 5))
        selectAll.tap()
        XCTAssertEqual(indicator.label, "Selected")
        XCTAssertEqual(selectAll.label, "Deselect All")

        selectAll.tap()
        XCTAssertEqual(indicator.label, "Not selected")
        XCTAssertFalse(app.buttons["transactionBulkBar.categorize"].isEnabled)

        app.buttons["uncategorized.selectionMode"].tap()
    }

    @MainActor
    func testSecondLongPressExitsSelectionModeLikeDone() {
        let app = openUncategorizedTransactions()
        let row = uncategorizedRows(app).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))

        let id = row.identifier.replacingOccurrences(
            of: "uncategorized.transactionRow.",
            with: ""
        )
        row.press(forDuration: 0.9)

        let selectionMode = app.buttons["uncategorized.selectionMode"]
        XCTAssertTrue(selectionMode.waitForExistence(timeout: 2))
        XCTAssertEqual(selectionMode.label, "Done")

        let indicator = app.descendants(matching: .any)["transaction.select.\(id)"]
        XCTAssertTrue(indicator.waitForExistence(timeout: 5))
        XCTAssertEqual(indicator.label, "Selected")

        app.buttons["uncategorized.transactionRow.\(id)"].press(forDuration: 0.9)
        XCTAssertEqual(selectionMode.label, "Select", "a second long press exits selection mode like Done")
        XCTAssertTrue(app.buttons["transactionBulkBar.categorize"].waitForNonExistence(timeout: 5))
    }

    @MainActor
    func testLongPressExitsSelectionModeAfterTapSelection() {
        let app = openUncategorizedTransactions()
        let selectionMode = app.buttons["uncategorized.selectionMode"]
        selectionMode.tap()

        let row = uncategorizedRows(app).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        let id = row.identifier.replacingOccurrences(
            of: "uncategorized.transactionRow.",
            with: ""
        )
        row.tap()

        let indicator = app.descendants(matching: .any)["transaction.select.\(id)"]
        XCTAssertTrue(indicator.waitForExistence(timeout: 5))
        XCTAssertEqual(indicator.label, "Selected")

        app.buttons["uncategorized.transactionRow.\(id)"].press(forDuration: 0.9)

        XCTAssertEqual(selectionMode.label, "Select", "long pressing exits selection mode and clears the selection")
        XCTAssertTrue(app.buttons["transactionBulkBar.categorize"].waitForNonExistence(timeout: 5))
    }

    @MainActor
    func testMoreMenuMarksSelectedTransactionsClearedAndUncleared() {
        let app = openUncategorizedTransactions()
        let row = uncategorizedRows(app).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        let id = row.identifier.replacingOccurrences(
            of: "uncategorized.transactionRow.",
            with: ""
        )

        let selectionMode = app.buttons["uncategorized.selectionMode"]
        selectionMode.tap()
        row.tap()

        let more = app.buttons["transactionBulkBar.more"]
        XCTAssertTrue(more.isEnabled)
        more.tap()
        let markCleared = app.buttons["Mark Cleared"]
        XCTAssertTrue(markCleared.waitForExistence(timeout: 5))
        markCleared.tap()

        selectionMode.tap()
        let status = app.descendants(matching: .any)["transaction.status.\(id)"]
        XCTAssertTrue(status.waitForExistence(timeout: 5))
        let cleared = expectation(
            for: NSPredicate(format: "label == %@", "Cleared"),
            evaluatedWith: status
        )
        wait(for: [cleared], timeout: 10)

        selectionMode.tap()
        app.buttons["uncategorized.transactionRow.\(id)"].tap()
        more.tap()
        let markUncleared = app.buttons["Mark Uncleared"]
        XCTAssertTrue(markUncleared.waitForExistence(timeout: 5))
        markUncleared.tap()

        selectionMode.tap()
        let uncleared = expectation(
            for: NSPredicate(format: "label == %@", "Uncleared"),
            evaluatedWith: status
        )
        wait(for: [uncleared], timeout: 10)
    }

    @MainActor
    func testQuickCategoryPickerOpensSplitEditorWithPrefilledFirstLine() {
        let app = openUncategorizedTransactions()
        let row = uncategorizedRows(app).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.tap()

        let none = app.buttons["None"]
        let split = app.buttons["categoryPicker.split"]
        XCTAssertTrue(none.waitForExistence(timeout: 5))
        XCTAssertTrue(split.waitForExistence(timeout: 5))
        XCTAssertGreaterThan(split.frame.midY, none.frame.midY)

        split.tap()
        let splitCategoryRows = app.buttons.matching(identifier: "addTransaction.splitLine.category")
        XCTAssertTrue(splitCategoryRows.firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(splitCategoryRows.count, 2)
        let splitAmounts = app.textFields.matching(identifier: "addTransaction.splitLine.amount")
        XCTAssertTrue(splitAmounts.firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(splitAmounts.count, 2)
        XCTAssertTrue((splitAmounts.element(boundBy: 0).value as? String ?? "").contains("25.00"))
        XCTAssertEqual(
            app.buttons.matching(identifier: "addTransaction.splitLine.useRemaining").count,
            0,
            "the original amount stays on the first split line"
        )
    }

    @MainActor
    func testBulkCategorizationUsesTheExistingCategoryPicker() {
        let app = openUncategorizedTransactions()

        app.buttons["uncategorized.selectionMode"].tap()
        let row = uncategorizedRows(app).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.tap()

        let categorize = app.buttons["transactionBulkBar.categorize"]
        XCTAssertTrue(categorize.isEnabled)
        categorize.tap()

        let groceries = app.buttons["Groceries"].firstMatch
        XCTAssertTrue(groceries.waitForExistence(timeout: 5))
        groceries.tap()

        XCTAssertTrue(
            app.buttons["budgetUncategorized"].waitForNonExistence(timeout: 10),
            "categorizing the only uncategorized demo transaction removes the banner"
        )
    }

    @MainActor
    func testSingleSelectionOpensSplitEditorWithPrefilledFirstLine() {
        let app = openUncategorizedTransactions()

        app.buttons["uncategorized.selectionMode"].tap()
        let row = uncategorizedRows(app).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.tap()
        let categorize = app.buttons["transactionBulkBar.categorize"]
        XCTAssertTrue(categorize.waitForExistence(timeout: 5))
        categorize.tap()

        let split = app.buttons["categoryPicker.split"]
        XCTAssertTrue(split.waitForExistence(timeout: 5))
        XCTAssertTrue(split.isEnabled, "one regular transaction can be split")
        split.tap()

        let splitCategoryRows = app.buttons.matching(identifier: "addTransaction.splitLine.category")
        XCTAssertTrue(splitCategoryRows.firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(
            splitCategoryRows.count,
            2,
            "the split editor is already expanded with two lines on its first presentation"
        )
        let splitAmounts = app.textFields.matching(identifier: "addTransaction.splitLine.amount")
        XCTAssertTrue(splitAmounts.firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(splitAmounts.count, 2)
        XCTAssertTrue((splitAmounts.element(boundBy: 0).value as? String ?? "").contains("25.00"))
        XCTAssertEqual(
            app.buttons.matching(identifier: "addTransaction.splitLine.useRemaining").count,
            0,
            "the original amount stays on the first split line"
        )
    }

    @MainActor
    private func openUncategorizedTransactions() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = [
            "-loadDemoData",
            "-seedUncategorized",
            "-initialTab", "1",
            "-transactionDisplayMode", "flat",
            "-uncategorizedTapAction", "categoryPicker",
        ]
        app.launch()

        let budgetTab = app.tabBars.buttons["Budget"]
        XCTAssertTrue(budgetTab.waitForExistence(timeout: 10))
        budgetTab.tap()

        let banner = app.buttons["budgetUncategorized"]
        XCTAssertTrue(banner.waitForExistence(timeout: 10), "demo data should seed one uncategorized transaction")
        banner.tap()

        XCTAssertTrue(app.navigationBars["Uncategorized"].waitForExistence(timeout: 5))
        return app
    }

    @MainActor
    private func uncategorizedRows(_ app: XCUIApplication) -> XCUIElementQuery {
        app.buttons.matching(
            NSPredicate(format: "identifier BEGINSWITH 'uncategorized.transactionRow.'")
        )
    }
}
