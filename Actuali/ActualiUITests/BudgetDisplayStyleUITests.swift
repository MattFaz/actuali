import XCTest

/// Budget layout preferences exercised through the user-visible Budget tab.
final class BudgetDisplayStyleUITests: XCTestCase {
    @MainActor private func budgetedCaption(in app: XCUIApplication) -> XCUIElement {
        app.staticTexts
            .matching(NSPredicate(format: "label BEGINSWITH 'Budgeted:'"))
            .firstMatch
    }

    @MainActor
    private func tapSwitch(_ toggle: XCUIElement) {
        let control = toggle.switches.firstMatch
        (control.exists ? control : toggle).tap()
    }

    @MainActor
    func testCleanStyleShowsCaptions() {
        let app = XCUIApplication()
        app.launchArguments = [
            "-loadDemoData", "-budgetDisplayStyle", "clean",
            "-showCleanBudgetOverview", "YES",
            "-showBudgetCheckInStrip", "YES",
        ]
        app.launch()

        app.tabBars.buttons["Budget"].tap()

        let groceries = app.buttons["Details for Groceries"].firstMatch
        XCTAssertTrue(groceries.waitForExistence(timeout: 10),
                      "demo data should show the Essentials categories")

        let checkInStrip = app.buttons["budgetFilter-all"]
        XCTAssertTrue(checkInStrip.waitForExistence(timeout: 5),
                      "the check-in strip should be visible in Clean")
        let overview = app.descendants(matching: .any)["budget.topBox"]
        XCTAssertTrue(overview.waitForExistence(timeout: 5),
                      "the Clean overview should be visible")
        XCTAssertLessThan(
            checkInStrip.frame.maxY,
            overview.frame.minY,
            "the check-in strip should sit above the Clean overview"
        )
        XCTAssertTrue(budgetedCaption(in: app).waitForExistence(timeout: 10),
                      "clean rows carry a 'Budgeted:' caption")
    }

    @MainActor
    func testDisplayOptionsSwitchesLayoutLive() {
        let app = XCUIApplication()
        // Seed clean explicitly: argument-domain values are volatile (the
        // init write-back was removed in actios-96wa), so this can't leak
        // into other tests, but a live tap below persists for real — start
        // from a known state regardless of what earlier runs left behind.
        app.launchArguments = [
            "-loadDemoData",
            "-budgetDisplayStyle", "clean",
            "-showCompactBudgetOverview", "YES",
            "-initialTab", "1",
        ]
        app.launch()

        XCTAssertTrue(budgetedCaption(in: app).waitForExistence(timeout: 10),
                      "starts in the clean layout")

        openBudgetViewMenu(in: app)
        chooseBudgetStyle("Compact", in: app)
        app.buttons["budgetView.done"].tap()
        XCTAssertTrue(
            app.descendants(matching: .any)["compactBudgetOverview"]
                .waitForExistence(timeout: 5),
            "switching to Compact replaces the Clean presentation live"
        )

        openBudgetViewMenu(in: app)
        let style = app.buttons["budgetView.style"]
        XCTAssertTrue(style.waitForExistence(timeout: 5))
        style.tap()
        // Wait for the dropdown before asserting an option is absent, so the
        // check cannot pass on an empty snapshot.
        XCTAssertTrue(app.buttons["Clean"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Detailed"].exists)
        app.buttons["Clean"].tap()
        app.buttons["budgetView.done"].tap()
        XCTAssertTrue(budgetedCaption(in: app).waitForExistence(timeout: 5),
                      "toggling back restores the clean rows")
    }

    @MainActor
    func testLegacyDetailedStyleOpensCompact() {
        let app = XCUIApplication()
        // NSArgumentDomain: seeds the persisted preference for this launch.
        app.launchArguments = [
            "-loadDemoData", "-budgetDisplayStyle", "detailed",
            "-showCompactBudgetOverview", "YES",
            "-collapsedBudgetGroups", "",
        ]
        app.launch()

        app.tabBars.buttons["Budget"].tap()

        let groceries = app.buttons.matching(
            NSPredicate(format: "label BEGINSWITH 'Details for Groceries'")
        ).firstMatch
        XCTAssertTrue(groceries.waitForExistence(timeout: 10),
                      "demo data should show the Essentials categories")
        XCTAssertTrue(app.descendants(matching: .any)["compactBudgetOverview"]
            .waitForExistence(timeout: 5), "the removed Detailed preference opens Compact")
    }

    @MainActor
    func testCompactStyleShowsDistinctOverviewAndAddsSpentColumnLive() {
        let app = XCUIApplication()
        app.launchArguments = [
            "-loadDemoData",
            "-budgetDisplayStyle", "compact",
            "-showCompactBudgetOverview", "YES",
            "-showCompactSpentColumn", "NO",
            "-showBudgetProgressBars", "NO",
            "-showCategoryStatusDots", "NO",
            "-showGroupTotals", "YES",
            "-showBudgetCheckInStrip", "YES",
            "-initialTab", "1",
        ]
        app.launch()

        let overview = app.descendants(matching: .any)["compactBudgetOverview"]
        XCTAssertTrue(overview.waitForExistence(timeout: 10),
                      "Compact should render its source-style pinned overview")
        let checkInStrip = app.buttons["budgetFilter-all"]
        XCTAssertTrue(checkInStrip.waitForExistence(timeout: 5))
        XCTAssertLessThan(
            checkInStrip.frame.maxY,
            overview.frame.minY,
            "the check-in strip should sit above the Compact overview"
        )
        let essentials = app.buttons["compactBudgetGroup.Essentials"]
        XCTAssertTrue(essentials.exists,
                      "Compact should render a dedicated group header with totals")
        let groceriesDetails = app.buttons["Details for Groceries"].firstMatch
        if essentials.label.contains("collapsed") {
            essentials.tap()
        }
        XCTAssertTrue(groceriesDetails.waitForExistence(timeout: 5))
        XCTAssertFalse(budgetedCaption(in: app).exists,
                       "Compact rows should not fall through to Clean")

        XCTAssertTrue(essentials.label.contains("budgeted"))
        XCTAssertTrue(essentials.label.contains("balance"))
        essentials.tap()
        XCTAssertTrue(groceriesDetails.waitForNonExistence(timeout: 5),
                      "collapsing the header hides only its category rows")
        XCTAssertTrue(essentials.exists,
                      "a collapsed group keeps its totals header visible")
        essentials.tap()
        XCTAssertTrue(groceriesDetails.waitForExistence(timeout: 5))

        let groceriesSpent = app.buttons.matching(
            NSPredicate(format: "label BEGINSWITH 'Transactions for Groceries in '")
        ).firstMatch
        XCTAssertFalse(groceriesSpent.exists,
                       "the launch argument seeds the Spent column off, so it is absent rather than an empty placeholder")

        openBudgetViewMenu(in: app)
        let spentToggle = app.switches["budgetView.showCompactSpentColumn"]
        scrollUntilHittable(spentToggle, in: app)
        XCTAssertTrue(spentToggle.waitForExistence(timeout: 5))
        tapSwitch(spentToggle)
        app.buttons["budgetView.done"].tap()

        XCTAssertTrue(groceriesSpent.waitForExistence(timeout: 5),
                      "turning on Spent should add the existing month-transactions action live")
    }

    @MainActor
    func testCompactTrackingStyleUsesNativeSummaryAndIncomeColumns() {
        let app = XCUIApplication()
        app.launchArguments = [
            "-loadDemoData",
            "-loadTrackingDemoData",
            "-budgetDisplayStyle", "compact",
            "-showCompactBudgetOverview", "YES",
            "-showCompactSpentColumn", "NO",
            "-hideBalances", "NO",
            "-collapsedBudgetGroups", "",
            "-initialTab", "1",
        ]
        app.launch()

        let overview = app.descendants(matching: .any)["compactBudgetOverview"]
        XCTAssertTrue(overview.waitForExistence(timeout: 10))
        XCTAssertTrue(overview.staticTexts["Income"].exists)
        XCTAssertTrue(overview.staticTexts["Projected"].exists)
        XCTAssertFalse(overview.staticTexts["To Budget"].exists,
                       "tracking budgets have no To Budget value")

        let incomeSection = app.descendants(matching: .any)["compactIncomeSection"]
        var scrollsLeft = 12
        while !incomeSection.exists, scrollsLeft > 0 {
            app.swipeUp()
            scrollsLeft -= 1
        }
        XCTAssertTrue(incomeSection.exists)
        XCTAssertTrue(incomeSection.staticTexts["Budgeted"].exists)
        XCTAssertTrue(incomeSection.staticTexts["Received"].exists)
        XCTAssertFalse(incomeSection.staticTexts["Balance"].exists,
                       "Income must not fabricate a Balance column")
        let salary = app.buttons["All transactions for Salary"]
        if !salary.exists {
            app.swipeUp()
        }
        XCTAssertTrue(salary.waitForExistence(timeout: 5),
                      "Income remains expanded")
        let salaryBudget = app.buttons.matching(
            NSPredicate(format: "label BEGINSWITH 'Edit budgeted amount for Salary'")
        ).firstMatch
        XCTAssertTrue(
            salaryBudget.waitForExistence(timeout: 5),
            "tracking income's Budgeted amount should open the same editor as expenses"
        )
        // "$" in a US locale, "USD" elsewhere; both are currency-aware.
        let salaryAmount = salaryBudget.label
        XCTAssertTrue(salaryAmount.contains("$") || salaryAmount.contains("USD"),
                      "the amount should be announced with its currency: \(salaryAmount)")
        salaryBudget.tap()
        XCTAssertTrue(app.navigationBars["Salary"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.textFields.firstMatch.exists)
        app.buttons["Cancel"].tap()
    }

    @MainActor
    func testCleanTrackingIncomeBudgetCanBeEdited() {
        let app = XCUIApplication()
        app.launchArguments = [
            "-loadDemoData",
            "-loadTrackingDemoData",
            "-budgetDisplayStyle", "clean",
            "-collapsedBudgetGroups", "",
            "-initialTab", "1",
        ]
        app.launch()

        let salaryBudget = app.buttons.matching(
            NSPredicate(format: "label BEGINSWITH 'Edit budgeted amount for Salary'")
        ).firstMatch
        scrollUntilHittable(salaryBudget, in: app)
        XCTAssertTrue(salaryBudget.isHittable, "Salary's budgeted amount should be editable in Clean")

        salaryBudget.tap()
        XCTAssertTrue(app.navigationBars["Salary"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.textFields.firstMatch.exists)
        app.buttons["Cancel"].tap()
    }

    @MainActor
    func testCompactOptionalOverviewAndProgressBarsAffectPresentation() {
        let app = XCUIApplication()
        app.launchArguments = [
            "-loadDemoData",
            "-budgetDisplayStyle", "compact",
            "-showCompactBudgetOverview", "NO",
            "-showBudgetProgressBars", "NO",
            "-showCategoryStatusDots", "NO",
            "-collapsedBudgetGroups", "",
            "-initialTab", "1",
        ]
        app.launch()

        let essentials = app.buttons["compactBudgetGroup.Essentials"]
        XCTAssertTrue(essentials.waitForExistence(timeout: 10))
        XCTAssertFalse(app.descendants(matching: .any)["compactBudgetOverview"].exists,
                       "the optional overview must leave no placeholder")
        let groceries = app.buttons.matching(
            NSPredicate(format: "label BEGINSWITH 'Details for Groceries'")
        ).firstMatch
        if essentials.label.contains("collapsed") {
            essentials.tap()
        }
        XCTAssertTrue(groceries.waitForExistence(timeout: 5),
                      "the progress assertions require an expanded fixture group")
        XCTAssertEqual(groceries.label, "Details for Groceries")
        let progressBar = app.descendants(matching: .any).matching(
            NSPredicate(format: "label MATCHES[c] '.*spent [0-9]+ percent.*'")
        ).firstMatch
        XCTAssertFalse(progressBar.exists,
                       "disabled progress mode displays no progress bar")

        openBudgetViewMenu(in: app)
        let sharedProgressBars = app.switches["budgetView.showBudgetProgressBars"]
        scrollUntilHittable(sharedProgressBars, in: app)
        XCTAssertTrue(sharedProgressBars.waitForExistence(timeout: 5))
        tapSwitch(sharedProgressBars)
        app.buttons["budgetView.done"].tap()
        XCTAssertEqual(groceries.label, "Details for Groceries",
                       "progress bars do not turn on the independent status-dot setting")
        XCTAssertTrue(
            progressBar.waitForExistence(timeout: 5),
            "progress mode adds a bar for an active category"
        )

        openBudgetViewMenu(in: app)
        let restoredProgressBars = app.switches["budgetView.showBudgetProgressBars"]
        scrollUntilHittable(restoredProgressBars, in: app)
        XCTAssertTrue(restoredProgressBars.waitForExistence(timeout: 5))
        tapSwitch(restoredProgressBars)
        app.buttons["budgetView.done"].tap()
        XCTAssertTrue(progressBar.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Details for Groceries"].exists)
    }

    @MainActor
    func testCompactAccessibilityDynamicTypeUsesStackedPresentation() {
        let app = XCUIApplication()
        app.launchArguments = [
            "-loadDemoData",
            "-budgetDisplayStyle", "compact",
            "-showCompactBudgetOverview", "YES",
            "-collapsedBudgetGroups", "",
            "-initialTab", "1",
            "-UIPreferredContentSizeCategoryName",
            "UICTContentSizeCategoryAccessibilityXXXL",
        ]
        app.launch()

        XCTAssertTrue(
            app.descendants(matching: .any)["compactBudgetOverview.stacked"]
                .waitForExistence(timeout: 10),
            "accessibility text sizes select the stacked overview"
        )
        let editGroceries = app.buttons.matching(
            NSPredicate(format: "label BEGINSWITH 'Edit budgeted amount for Groceries'")
        ).firstMatch
        var scrollsLeft = 8
        while !editGroceries.exists, scrollsLeft > 0 {
            app.swipeUp()
            scrollsLeft -= 1
        }
        XCTAssertTrue(
            editGroceries.waitForExistence(timeout: 5),
            "stacking keeps category amount actions available without compact-cell shrinking"
        )
    }

    @MainActor
    func testCompactLongNamesRemainDiscoverableWhileAmountsArePrivate() {
        let app = XCUIApplication()
        app.launchArguments = [
            "-loadDemoData",
            "-budgetDisplayStyle", "compact",
            "-hideBalances", "YES",
            "-showGroupTotals", "YES",
            "-collapsedBudgetGroups", "",
            "-initialTab", "1",
        ]
        app.launch()

        let groceriesBudget = app.buttons.matching(
            NSPredicate(format: "label BEGINSWITH 'Edit budgeted amount for Groceries'")
        ).firstMatch
        XCTAssertTrue(groceriesBudget.waitForExistence(timeout: 10))
        XCTAssertTrue(groceriesBudget.label.contains("••••"),
                      "privacy masking also covers action accessibility values")

        let longGroup = app.buttons["compactBudgetGroup.Health & Wellness"]
        var scrollsLeft = 10
        while !longGroup.exists, scrollsLeft > 0 {
            app.swipeUp()
            scrollsLeft -= 1
        }
        XCTAssertTrue(longGroup.exists,
                      "long group names remain exposed without truncating their identity")
        XCTAssertTrue(longGroup.label.contains("••••"),
                      "group totals respect global privacy masking")

        let longCategory = app.buttons["All transactions for Starting Balances"]
        scrollsLeft = 10
        while !longCategory.exists, scrollsLeft > 0 {
            app.swipeUp()
            scrollsLeft -= 1
        }
        XCTAssertTrue(longCategory.exists,
                      "long category names remain exposed in the fixed title column")
    }

    @MainActor
    func testCategoryNameOpensCompactEditor() {
        let app = XCUIApplication()
        app.launchArguments = [
            "-loadDemoData", "-budgetDisplayStyle", "clean", "-initialTab", "1",
        ]
        app.launch()

        let groceries = app.buttons["Details for Groceries"].firstMatch
        XCTAssertTrue(groceries.waitForExistence(timeout: 10))
        groceries.tap()

        // Actua's layout: the balance up top, the actions and settings
        // below, then the month's recent activity.
        XCTAssertTrue(app.navigationBars["Groceries"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.descendants(matching: .any)["categoryDetails.balance"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["categoryEditor.currentAmount"].exists)
        XCTAssertTrue(
            app.descendants(matching: .any)["categoryEditor.quickAssignHeader"]
                .waitForExistence(timeout: 5)
        )
        XCTAssertTrue(app.buttons["categoryEditor.note"].waitForExistence(timeout: 5))
        let allTransactions = app.buttons["categoryDetails.allTransactions"]
        if !allTransactions.exists {
            app.swipeUp()
        }
        XCTAssertTrue(allTransactions.waitForExistence(timeout: 5))
    }

    /// A template run with nothing to apply reports back in an alert, since a
    /// row at the end of the list would be off screen.
    @MainActor
    func testCategoryDetailsReportsATemplateRunWithNothingToApply() {
        let app = XCUIApplication()
        app.launchArguments = [
            "-loadDemoData", "-demoGoalTemplatesEnabled", "-budgetDisplayStyle", "clean", "-initialTab", "1",
        ]
        app.launch()

        let groceries = app.buttons["Details for Groceries"].firstMatch
        XCTAssertTrue(groceries.waitForExistence(timeout: 10))
        groceries.tap()
        XCTAssertTrue(app.descendants(matching: .any)["categoryDetails.balance"].waitForExistence(timeout: 10))

        let apply = app.buttons["Apply Budget Template"]
        if !apply.isHittable {
            app.swipeUp()
        }
        apply.tap()
        XCTAssertTrue(app.alerts.staticTexts["No templates to apply for this category."].waitForExistence(timeout: 5))
    }

    @MainActor
    func testCategoryDetailsRenamesFromTheMoreMenu() {
        let app = XCUIApplication()
        app.launchArguments = [
            "-loadDemoData", "-budgetDisplayStyle", "clean", "-initialTab", "1",
        ]
        app.launch()

        let groceries = app.buttons["Details for Groceries"].firstMatch
        XCTAssertTrue(groceries.waitForExistence(timeout: 10))
        groceries.tap()
        XCTAssertTrue(app.navigationBars["Groceries"].waitForExistence(timeout: 10))

        app.navigationBars["Groceries"].buttons["More"].tap()
        // By label: iOS 27's toolbar overflow menu drops its items' identifiers.
        let rename = app.buttons["Rename Category"]
        XCTAssertTrue(rename.waitForExistence(timeout: 5))
        rename.tap()
        let field = app.alerts.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        replaceText("Food Shopping", in: field)
        app.alerts.buttons["Save"].tap()

        XCTAssertTrue(app.navigationBars["Food Shopping"].waitForExistence(timeout: 5),
                      "the title follows the rename while the sheet stays open")
    }

    @MainActor
    func testCheckInStripFiltersUnassignedCategoriesInPlace() {
        let app = XCUIApplication()
        app.launchArguments = [
            "-loadDemoData", "-budgetDisplayStyle", "clean",
            "-showBudgetCheckInStrip", "YES", "-initialTab", "1",
        ]
        app.launch()

        // Parking has no activity in the demo. Clearing its budget makes it
        // a real Not Funded check-in result through the normal write path.
        let editParking = app.buttons["Edit budgeted amount for Parking"]
        // Slow swipes: the pinned summary and status strip leave a short List
        // viewport, and a full-velocity swipe scrolls Parking straight past
        // the hittable band and off the other side.
        var scrollsLeft = 20
        while !editParking.isHittable, scrollsLeft > 0 {
            app.swipeUp(velocity: .slow)
            scrollsLeft -= 1
        }
        XCTAssertTrue(editParking.isHittable, "Parking's edit button not reachable")
        editParking.tap()

        let amount = app.textFields.firstMatch
        XCTAssertTrue(amount.waitForExistence(timeout: 5))
        amount.tap()
        amount.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 10))
        app.buttons["Save"].tap()
        XCTAssertTrue(amount.waitForNonExistence(timeout: 5))

        for _ in 0..<8 {
            app.swipeDown()
        }
        tapBudgetFilter(app, "unassigned")

        XCTAssertTrue(app.buttons["Details for Parking"].waitForExistence(timeout: 5),
                      "the horizontal check-in filter keeps matching categories in the budget table")
        XCTAssertFalse(app.buttons["Details for Groceries"].exists)
    }

    /// Clean rows used to carry hide/show `.swipeActions`, which swallowed the
    /// shared horizontal month swipe (GH #425). Compact has the same guard in
    /// `CompactBudgetParityUITests.testKeepsSharedMonthSwipeNavigation`.
    @MainActor
    func testCleanStyleKeepsMonthSwipeNavigation() {
        let app = XCUIApplication()
        app.launchArguments = [
            "-loadDemoData", "-budgetDisplayStyle", "clean", "-initialTab", "1",
        ]
        app.launch()

        let currentMonth = monthTitle(offset: 0)
        let nextMonth = monthTitle(offset: 1)
        XCTAssertTrue(app.buttons[currentMonth].waitForExistence(timeout: 10))

        app.swipeLeft()
        XCTAssertTrue(app.buttons[nextMonth].waitForExistence(timeout: 5),
                      "the shared horizontal gesture advances Clean by one month")
        app.swipeRight()
        XCTAssertTrue(app.buttons[currentMonth].waitForExistence(timeout: 5))
    }

    /// The hide/show action moved off the clean income row's swipe (GH #425)
    /// into its context menu, matching Compact's income row.
    @MainActor
    func testCleanIncomeContextMenuOffersHide() {
        let app = XCUIApplication()
        app.launchArguments = [
            "-loadDemoData", "-budgetDisplayStyle", "clean",
            "-collapsedBudgetGroups", "", "-initialTab", "1",
        ]
        app.launch()

        let salary = app.buttons["All transactions for Salary"]
        scrollUntilHittable(salary, in: app)
        XCTAssertTrue(salary.isHittable)
        salary.press(forDuration: 1)
        XCTAssertTrue(app.buttons["Hide"].firstMatch.waitForExistence(timeout: 5),
                      "the clean income row offers hide/show without a swipe action")
    }

    /// The widgets' bars follow a row's hidden bar, so its menu offers to
    /// hide the bar while the Budget tab's own bars are off too.
    @MainActor
    func testCategoryMenuOffersHideProgressBarWithBarsOff() {
        let app = XCUIApplication()
        app.launchArguments = [
            "-loadDemoData", "-budgetDisplayStyle", "clean", "-showBudgetProgressBars", "NO",
            "-hiddenBudgetProgressCategoryIDs", "()", "-collapsedBudgetGroups", "", "-initialTab", "1",
        ]
        app.launch()

        let groceries = app.buttons.matching(
            NSPredicate(format: "label BEGINSWITH %@", "Transactions for Groceries in")
        ).firstMatch
        XCTAssertTrue(groceries.waitForExistence(timeout: 10))
        scrollUntilHittable(groceries, in: app)
        groceries.press(forDuration: 1.2)
        XCTAssertTrue(app.buttons["Hide progress bar"].firstMatch.waitForExistence(timeout: 5),
                      "a category's menu offers to hide its bar with the Budget tab's bars off")
    }
}
