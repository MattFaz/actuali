import XCTest

final class CompactBudgetParityUITests: XCTestCase {
    @MainActor
    func testExpenseCellsReachExistingActionFlows() {
        let app = XCUIApplication()
        app.launchArguments = [
            "-loadDemoData",
            "-budgetDisplayStyle", "compact",
            "-showCompactSpentColumn", "YES",
            "-showBudgetProgressBars", "NO",
            "-showCategoryStatusDots", "NO",
            "-useNarrowCurrencySymbol", "YES",
            "-initialTab", "1",
        ]
        app.launch()

        let details = app.buttons["Details for Groceries"]
        ensureGroupExpanded("Essentials", revealing: details, in: app)
        XCTAssertTrue(details.waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["budgetFilter-all"].exists)
        XCTAssertTrue(app.buttons["budget.monthStepper"].exists)

        details.press(forDuration: 1)
        let allTransactions = app.buttons["All Transactions"]
        XCTAssertTrue(allTransactions.waitForExistence(timeout: 5))
        allTransactions.tap()
        XCTAssertTrue(app.navigationBars["Groceries"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["All Time"].exists)
        tapBackButton(app)

        openBudgetMoreMenu(in: app)
        XCTAssertTrue(app.buttons["New Category"].waitForExistence(timeout: 5))
        let newGroup = app.buttons["New Group"]
        XCTAssertTrue(newGroup.exists)
        newGroup.tap()
        XCTAssertTrue(app.navigationBars["New Group"].waitForExistence(timeout: 5))
        app.buttons["Cancel"].tap()

        details.tap()
        XCTAssertTrue(app.descendants(matching: .any)["categoryDetails.balance"].waitForExistence(timeout: 5),
                      "the category name opens Category Details")
        app.buttons["categoryDetails.close"].tap()

        let editBudget = app.buttons.matching(
            NSPredicate(format: "label BEGINSWITH 'Edit budgeted amount for Groceries'")
        ).firstMatch
        XCTAssertTrue(editBudget.waitForExistence(timeout: 5))
        XCTAssertTrue(editBudget.label.contains("$"),
                      "VoiceOver gets the full budget-currency value while the cell omits its symbol")
        editBudget.tap()
        XCTAssertTrue(app.navigationBars["Groceries"].waitForExistence(timeout: 5),
                      "Budgeted opens the existing edit sheet")
        XCTAssertTrue(app.textFields.firstMatch.exists)
        app.buttons["Cancel"].tap()

        let spent = app.buttons.matching(
            NSPredicate(format: "label BEGINSWITH 'Transactions for Groceries in '")
        ).firstMatch
        XCTAssertTrue(spent.waitForExistence(timeout: 5))
        XCTAssertTrue(spent.label.contains("$"))
        XCTAssertTrue(spent.label.contains(currentMonthTitle()),
                      "Spent targets the displayed month")
        spent.tap()
        XCTAssertTrue(app.navigationBars["Groceries"].waitForExistence(timeout: 5),
                      "Spent opens the category's transaction destination")
        XCTAssertTrue(app.searchFields.firstMatch.waitForExistence(timeout: 5))
        tapBackButton(app)

        let balance = app.buttons.matching(
            NSPredicate(format: "label BEGINSWITH 'Move money from Groceries'")
        ).firstMatch
        XCTAssertTrue(balance.waitForExistence(timeout: 5))
        XCTAssertTrue(balance.label.contains("$"))
        XCTAssertTrue(balance.label.localizedCaseInsensitiveContains("positive"),
                      "VoiceOver communicates balance status without relying on green")
        balance.tap()
        XCTAssertTrue(app.navigationBars["Move Money"].waitForExistence(timeout: 5),
                      "a nonzero Balance opens the existing move-money sheet")
        app.buttons["Cancel"].tap()
    }

    @MainActor
    func testKeepsSharedMonthSwipeNavigation() {
        let app = XCUIApplication()
        app.launchArguments = [
            "-loadDemoData",
            "-budgetDisplayStyle", "compact",
            "-initialTab", "1",
        ]
        app.launch()

        let currentMonth = monthTitle(offset: 0)
        let nextMonth = monthTitle(offset: 1)
        XCTAssertTrue(app.buttons[currentMonth].waitForExistence(timeout: 10))

        app.swipeLeft()
        XCTAssertTrue(app.buttons[nextMonth].waitForExistence(timeout: 5),
                      "the shared horizontal gesture advances Compact by one month")
        app.swipeRight()
        XCTAssertTrue(app.buttons[currentMonth].waitForExistence(timeout: 5))
    }

    @MainActor
    func testCategoryFilterUsesSharedEmptyAndRecoveryFlow() {
        let app = XCUIApplication()
        app.launchArguments = [
            "-loadDemoData",
            "-budgetDisplayStyle", "compact",
            "-initialTab", "1",
        ]
        app.launch()

        let groceries = app.buttons.matching(
            NSPredicate(format: "label BEGINSWITH 'Details for Groceries'")
        ).firstMatch
        ensureGroupExpanded("Essentials", revealing: groceries, in: app)
        XCTAssertTrue(groceries.waitForExistence(timeout: 10))
        tapBudgetFilter(app, "overspent")

        XCTAssertTrue(app.staticTexts["No Matching Categories"].waitForExistence(timeout: 5))
        XCTAssertFalse(groceries.exists)
        app.buttons["Show All Categories"].tap()
        XCTAssertTrue(groceries.waitForExistence(timeout: 5))
    }

    @MainActor
    func testEmptyCategoryStatusDotAndProgressBarRespectIndependentSettings() {
        let app = XCUIApplication()
        app.launchArguments = [
            "-loadDemoData",
            "-budgetDisplayStyle", "compact",
            "-showBudgetProgressBars", "YES",
            "-showCategoryStatusDots", "YES",
            "-initialTab", "1",
        ]
        app.launch()

        let editParking = app.buttons.matching(
            NSPredicate(format: "label BEGINSWITH 'Edit budgeted amount for Parking'")
        ).firstMatch
        ensureGroupExpanded("Transport", revealing: editParking, in: app)
        scrollUntilHittable(editParking, in: app)
        XCTAssertTrue(editParking.waitForExistence(timeout: 5))
        editParking.tap()

        let amount = app.textFields.firstMatch
        XCTAssertTrue(amount.waitForExistence(timeout: 5))
        amount.tap()
        amount.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 10))
        app.buttons["Save"].tap()
        XCTAssertTrue(amount.waitForNonExistence(timeout: 5))

        let emptyStatus = app.buttons["Details for Parking, No money assigned"]
        XCTAssertTrue(emptyStatus.waitForExistence(timeout: 5),
                      "the status-dot setting describes an empty category")
        let emptyBar = app.descendants(matching: .any)["No money assigned, spent 0 percent"]
        XCTAssertFalse(emptyBar.exists,
                       "a category with no budget or activity has no progress to visualize")

        openBudgetViewMenu(in: app)
        let sharedProgressBars = app.switches["budgetView.showBudgetProgressBars"]
        scrollUntilHittable(sharedProgressBars, in: app, maxSwipes: 12, velocity: .slow)
        XCTAssertTrue(sharedProgressBars.waitForExistence(timeout: 5))
        tapSwitch(sharedProgressBars)
        app.buttons["budgetView.done"].tap()
        XCTAssertTrue(emptyStatus.waitForExistence(timeout: 5),
                      "turning off progress bars leaves status dots alone")
        XCTAssertFalse(emptyBar.exists)

        openBudgetViewMenu(in: app)
        let restoredProgressBars = app.switches["budgetView.showBudgetProgressBars"]
        let statusDots = app.switches["budgetView.showCategoryStatusDots"]
        scrollUntilHittable(restoredProgressBars, in: app, maxSwipes: 12, velocity: .slow)
        XCTAssertTrue(restoredProgressBars.waitForExistence(timeout: 5))
        tapSwitch(restoredProgressBars)
        scrollUntilHittable(statusDots, in: app, maxSwipes: 12, velocity: .slow)
        XCTAssertTrue(statusDots.waitForExistence(timeout: 5))
        tapSwitch(statusDots)
        app.buttons["budgetView.done"].tap()
        XCTAssertTrue(emptyStatus.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Details for Parking"].exists)
        XCTAssertFalse(emptyBar.exists)

        openBudgetViewMenu(in: app)
        let restoredStatusDots = app.switches["budgetView.showCategoryStatusDots"]
        scrollUntilHittable(restoredStatusDots, in: app, maxSwipes: 12, velocity: .slow)
        XCTAssertTrue(restoredStatusDots.waitForExistence(timeout: 5))
        tapSwitch(restoredStatusDots)
        app.buttons["budgetView.done"].tap()
    }

    @MainActor
    func testIncomeNameAndReceivedReachTheirTransactionScopes() {
        let app = XCUIApplication()
        app.launchArguments = [
            "-loadDemoData",
            "-loadTrackingDemoData",
            "-budgetDisplayStyle", "compact",
            "-collapsedBudgetGroups", "",
            "-initialTab", "1",
        ]
        app.launch()

        let salary = app.buttons["All transactions for Salary"]
        scrollUntilHittable(salary, in: app)
        XCTAssertTrue(salary.waitForExistence(timeout: 5))
        salary.tap()
        XCTAssertTrue(app.navigationBars["Salary"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["All Time"].exists,
                      "the Income name opens all-time transactions")
        tapBackButton(app)

        let received = app.buttons.matching(
            NSPredicate(format: "label BEGINSWITH 'Transactions for Salary in '")
        ).firstMatch
        scrollUntilHittable(received, in: app)
        XCTAssertTrue(received.waitForExistence(timeout: 5))
        received.tap()
        XCTAssertTrue(app.navigationBars["Salary"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts[currentMonthTitle()].exists,
                      "Received opens transactions for the displayed month")
    }

    @MainActor
    func testIncomeContextMenuHidesAndShowsCategory() {
        let app = XCUIApplication()
        app.launchArguments = [
            "-loadDemoData", "-budgetDisplayStyle", "compact",
            "-showHiddenCategories", "YES", "-collapsedBudgetGroups", "",
            "-initialTab", "1",
        ]
        app.launch()

        let salary = app.buttons["All transactions for Salary"]
        scrollUntilHittable(salary, in: app)
        XCTAssertTrue(salary.isHittable)
        salary.press(forDuration: 1)
        let hide = app.buttons["Hide"].firstMatch
        XCTAssertTrue(hide.waitForExistence(timeout: 5))
        hide.tap()

        // Hidden rows stay visible in this mode, so the inverse action must appear.
        scrollUntilHittable(salary, in: app)
        salary.press(forDuration: 1)
        let show = app.buttons["Show"].firstMatch
        XCTAssertTrue(show.waitForExistence(timeout: 5))
        show.tap()

        salary.press(forDuration: 1)
        XCTAssertTrue(hide.waitForExistence(timeout: 5))
    }

    /// The whole row opens the menu, not only what is drawn in it.
    @MainActor
    func testLongPressBesideACategoryNameOpensItsMenu() {
        let app = XCUIApplication()
        app.launchArguments = [
            "-loadDemoData", "-budgetDisplayStyle", "compact",
            "-showCategoryStatusDots", "NO", "-collapsedBudgetGroups", "",
            "-initialTab", "1",
        ]
        app.launch()
        func pressBeside(_ name: XCUIElement) {
            name.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5))
                .withOffset(CGVector(dx: 20, dy: 0))
                .press(forDuration: 1)
        }

        let rent = app.buttons["Details for Rent"]
        XCTAssertTrue(rent.waitForExistence(timeout: 10))
        pressBeside(rent)
        let details = app.buttons["Category Details"]
        XCTAssertTrue(details.waitForExistence(timeout: 5), "an expense row should open its menu")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        XCTAssertTrue(details.waitForNonExistence(timeout: 5))

        let salary = app.buttons["All transactions for Salary"]
        scrollUntilHittable(salary, in: app)
        pressBeside(salary)
        XCTAssertTrue(app.buttons["Hide"].firstMatch.waitForExistence(timeout: 5), "an income row should open its menu")
    }

    @MainActor
    func testGroupHeaderTapCollapsesAndLongPressOpensMenu() {
        let app = XCUIApplication()
        app.launchArguments = [
            "-loadDemoData", "-budgetDisplayStyle", "compact",
            "-showBudgetProgressBars", "NO", "-showCategoryStatusDots", "NO",
            "-initialTab", "1",
        ]
        app.launch()

        let details = app.buttons["Details for Groceries"]
        ensureGroupExpanded("Essentials", revealing: details, in: app)
        let group = app.buttons["compactBudgetGroup.Essentials"]
        group.tap()
        XCTAssertTrue(details.waitForNonExistence(timeout: 5))
        group.tap()
        XCTAssertTrue(details.waitForExistence(timeout: 5))

        group.press(forDuration: 1)
        XCTAssertTrue(app.buttons["Rename Group"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Hide Group"].exists)

        // Closing the menu runs the dismissal preview and brings the row back.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7)).tap()
        XCTAssertTrue(app.buttons["Rename Group"].waitForNonExistence(timeout: 5))
        XCTAssertTrue(group.isHittable)
        XCTAssertTrue(details.exists, "the group stays expanded after the menu closes")
    }

    @MainActor
    private func ensureGroupExpanded(
        _ name: String,
        revealing element: XCUIElement,
        in app: XCUIApplication
    ) {
        let group = app.buttons["compactBudgetGroup.\(name)"]
        scrollUntilHittable(group, in: app)
        XCTAssertTrue(group.isHittable)
        if group.label.contains("collapsed") {
            group.tap()
        }
        XCTAssertTrue(element.waitForExistence(timeout: 5))
    }

    /// The system back button is identified as "BackButton" on iOS 26 and
    /// newer and only labelled "Back" on iOS 18, so match either.
    @MainActor
    private func tapBackButton(_ app: XCUIApplication) {
        app.navigationBars.buttons.matching(
            NSPredicate(format: "identifier == 'BackButton' OR label == 'Back'")
        ).firstMatch.tap()
    }

    @MainActor
    private func tapSwitch(_ toggle: XCUIElement) {
        let control = toggle.switches.firstMatch
        (control.exists ? control : toggle).tap()
    }

    private func currentMonthTitle() -> String {
        monthTitle(offset: 0)
    }
}
