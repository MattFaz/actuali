import XCTest

/// The Budget tab's More menu: category, month and budget actions.
final class BudgetMoreMenuUITests: XCTestCase {
    @MainActor private func launchBudgetTab(
        _ app: XCUIApplication,
        arguments: [String] = ["-showHiddenCategories", "NO"]
    ) {
        app.launchArguments = ["-loadDemoData", "-initialTab", "1", "-budgetDisplayStyle", "clean"] + arguments
        app.launch()
        app.tabBars.buttons["Budget"].tap()
    }

    @MainActor
    func testWholeMenuFitsOnScreen() {
        let app = XCUIApplication()
        launchBudgetTab(app)
        openBudgetMoreMenu(in: app)

        for action in ["New Category", "New Group", "Reorder", "Month Note", "Copy Last Month's Budget",
                       "Set Budgets to Zero", "Templates", "View", "Switch Budget"] {
            let item = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", action)).firstMatch
            XCTAssertTrue(item.waitForExistence(timeout: 5), "the More menu should offer '\(action)'")
            XCTAssertTrue(item.isHittable, "'\(action)' should not need scrolling")
        }
        for action in ["Check", "Apply", "Overwrite", "End of Month Cleanup"] {
            XCTAssertFalse(app.buttons[action].exists, "'\(action)' belongs in Templates")
        }
        for action in ["Show Hidden Categories", "Expand All Groups", "Collapse All Groups", "Display Options"] {
            XCTAssertFalse(app.buttons[action].exists, "'\(action)' belongs in View")
        }
    }

    @MainActor
    func testNewCategoryOpensItsForm() {
        let app = XCUIApplication()
        launchBudgetTab(app)
        openBudgetMoreMenu(in: app)
        app.buttons["New Category"].tap()
        XCTAssertTrue(app.navigationBars["New Category"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testReplacingAmountsAsksFirst() {
        let app = XCUIApplication()
        launchBudgetTab(app, arguments: ["-showCleanBudgetOverview", "YES"])
        // "To Budget, $36,027.18" moves with every budgeted amount.
        let toBudget = app.buttons["budgetToBudgetAction"]
        XCTAssertTrue(toBudget.waitForExistence(timeout: 10))
        let before = toBudget.label

        openBudgetMoreMenu(in: app)
        app.buttons["Set Budgets to Zero"].tap()
        let question = app.alerts["Set Budgets to Zero"]
        XCTAssertTrue(question.waitForExistence(timeout: 5), "zeroing a budgeted month should ask first")
        question.buttons["Cancel"].tap()
        XCTAssertTrue(question.waitForNonExistence(timeout: 5))
        XCTAssertEqual(toBudget.label, before, "Cancel should leave the month as it was")

        openBudgetMoreMenu(in: app)
        app.buttons["Set Budgets to Zero"].tap()
        XCTAssertTrue(question.waitForExistence(timeout: 5))
        question.buttons["Replace"].tap()
        let zeroed = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label != %@", before), object: toBudget
        )
        wait(for: [zeroed], timeout: 10)

        // With nothing left to lose, the same action runs straight away.
        openBudgetMoreMenu(in: app)
        app.buttons["Set Budgets to Zero"].tap()
        XCTAssertFalse(question.waitForExistence(timeout: 2), "an empty month has nothing to replace")
    }

    @MainActor
    func testMenuCanSelectCurrentAndOtherBudgets() {
        let app = XCUIApplication()
        launchBudgetTab(app, arguments: ["-connectedServerSettings", "-budgetSelectionFixture"])
        openBudgetMoreMenu(in: app)

        let switchBudget = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Switch Budget'")).firstMatch
        XCTAssertTrue(switchBudget.waitForExistence(timeout: 5), "the More menu should offer Switch Budget")
        switchBudget.tap()

        // Labels, not identifiers: iOS 27 drops identifiers on menu items.
        let currentBudget = app.buttons["Demo Budget"]
        let otherBudget = app.buttons["Other Budget"]
        let encryptedBudget = app.buttons["Encrypted Budget"]
        XCTAssertTrue(currentBudget.waitForExistence(timeout: 5))
        // isSelected would be the direct check, but iOS 27 drops traits on
        // menu items; the open budget is the one row that can't be picked.
        XCTAssertFalse(currentBudget.isEnabled,
                       "the current budget should not be selectable again")
        XCTAssertTrue(otherBudget.waitForExistence(timeout: 5),
                      "the selector should offer other server budgets")
        XCTAssertTrue(encryptedBudget.waitForExistence(timeout: 5),
                      "encrypted budgets should also be selectable")
        XCTAssertTrue(otherBudget.isEnabled)
        XCTAssertTrue(encryptedBudget.isEnabled)
    }

    @MainActor
    func testSwitchBudgetNamesTheOpenBudgetWhenOffline() {
        let app = XCUIApplication()
        launchBudgetTab(app, arguments: ["-budgetSelectionFixture"])
        openBudgetMoreMenu(in: app)

        let switchBudget = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Switch Budget'")).firstMatch
        XCTAssertTrue(switchBudget.waitForExistence(timeout: 5),
                      "Switch Budget should stay available without a connection")
        XCTAssertTrue(switchBudget.label.contains("Demo Budget"),
                      "Switch Budget should name the loaded budget when offline")
    }

    @MainActor
    func testHiddenCategoriesToggleLivesInTheMenu() {
        let app = XCUIApplication()
        launchBudgetTab(app)

        let hiddenCategories = app.buttons["Show Hidden Categories"]
        openBudgetMoreMenu(in: app, submenu: "View")
        XCTAssertTrue(hiddenCategories.waitForExistence(timeout: 5))
        XCTAssertFalse(hiddenCategories.isSelected, "launch arguments start hidden categories off")
        hiddenCategories.tap()

        openBudgetMoreMenu(in: app, submenu: "View")
        XCTAssertTrue(hiddenCategories.waitForExistence(timeout: 5))
        XCTAssertTrue(hiddenCategories.isSelected, "tapping the toggle shows hidden categories")
        hiddenCategories.tap()

        openBudgetMoreMenu(in: app, submenu: "View")
        XCTAssertTrue(hiddenCategories.waitForExistence(timeout: 5))
        XCTAssertFalse(hiddenCategories.isSelected, "restore the seeded preference for other tests")
    }

    @MainActor
    func testTemplatesStayVisibleButDisabledUntilEnabled() {
        let app = XCUIApplication()
        launchBudgetTab(app)
        openBudgetMoreMenu(in: app, submenu: "Templates")
        for action in ["Check", "Apply", "Overwrite", "End of Month Cleanup"] {
            let option = app.buttons[action]
            XCTAssertTrue(option.waitForExistence(timeout: 5), "'\(action)' should stay visible")
            XCTAssertFalse(option.isEnabled, "'\(action)' is disabled until Budget Goal Templates is enabled")
        }
    }

    @MainActor
    func testEnvelopeBudgetOffersAllTemplateActionsWhenEnabled() {
        assertTemplateActions(tracking: false)
    }

    @MainActor
    func testTrackingBudgetOffersTemplatesWithoutCleanup() {
        assertTemplateActions(tracking: true)
    }

    @MainActor private func assertTemplateActions(tracking: Bool) {
        let app = XCUIApplication()
        app.launchArguments = ["-loadDemoData", "-demoGoalTemplatesEnabled", "-initialTab", "4"]
        if tracking {
            app.launchArguments.append("-loadTrackingDemoData")
        }
        app.launch()

        app.tabBars.buttons["Budget"].tap()
        openBudgetMoreMenu(in: app, submenu: "Templates")
        for action in ["Check", "Apply", "Overwrite"] {
            let option = app.buttons[action]
            XCTAssertTrue(option.waitForExistence(timeout: 5))
            XCTAssertTrue(option.isEnabled, "'\(action)' should be enabled when Goal Templates is on")
        }
        let cleanup = app.buttons["End of Month Cleanup"]
        XCTAssertEqual(cleanup.exists, !tracking)
        if !tracking {
            XCTAssertTrue(cleanup.isEnabled)
        }
    }
}
