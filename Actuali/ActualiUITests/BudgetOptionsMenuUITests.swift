import XCTest

/// The More menu’s month note and display options sheet.
final class BudgetOptionsMenuUITests: XCTestCase {
    @MainActor private func launchBudgetTab(_ app: XCUIApplication) {
        app.launchArguments = [
            "-loadDemoData",
            "-initialTab", "1",
            "-budgetDisplayStyle", "clean",
            "-hideZeroBudgetCategories", "NO",
            "-showCompactBudgetOverview", "YES",
            "-showCleanBudgetOverview", "YES",
            "-showBudgetedAmounts", "YES",
            "-showCompactSpentColumn", "NO",
            "-showBudgetProgressBars", "NO",
            "-showCategoryStatusDots", "YES",
            "-showInverseBudgetProgressBars", "NO",
            "-showOverspentBadge", "YES",
            "-showBalancePills", "YES",
            "-showGoalIcons", "YES",
            "-hideIncomeGroup", "NO",
            "-showGroupTotals", "YES",
            "-showBudgetCheckInStrip", "YES",
            "-showHiddenCategories", "NO",
        ]
        app.launch()
        app.tabBars.buttons["Budget"].tap()
    }

    @MainActor private func firstBudgetProgressBar(in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(
            NSPredicate(format: "label MATCHES[c] '.*spent [0-9]+ percent.*'")
        ).firstMatch
    }

    @MainActor private func closeBudgetViewSheet(_ app: XCUIApplication) {
        let done = app.buttons["budgetView.done"]
        XCTAssertTrue(done.waitForExistence(timeout: 5))
        done.tap()
    }

    @MainActor private func budgetViewToggle(
        _ app: XCUIApplication,
        _ identifier: String
    ) -> XCUIElement {
        let toggle = app.switches[identifier]
        for _ in 0..<12 where !toggle.exists {
            app.swipeUp(velocity: .slow)
        }
        XCTAssertTrue(toggle.waitForExistence(timeout: 5),
                      "Display options toggle \(identifier) should be present")
        scrollUntilHittable(toggle, in: app, maxSwipes: 12, velocity: .slow)
        XCTAssertTrue(toggle.isHittable, "Display options toggle \(identifier) should be reachable")
        return toggle
    }

    @MainActor private func isOn(_ toggle: XCUIElement) -> Bool {
        (toggle.value as? String) == "1"
    }

    @MainActor private func tapSwitch(_ toggle: XCUIElement) {
        let previousValue = toggle.value as? String
        tapControl(toggle) {
            (toggle.value as? String) != previousValue
        }
    }

    @MainActor
    func testMenuGroupsBudgetSettings() {
        let app = XCUIApplication()
        launchBudgetTab(app)

        openBudgetMoreMenu(in: app)
        XCTAssertFalse(app.buttons["Style"].exists, "Style belongs in Display Options")
        XCTAssertFalse(app.buttons["Budget type"].exists, "the budget type is set in More → Connection & Data")
        XCTAssertFalse(app.buttons["Show Overview"].exists, "display options should be inside their sheet")
        XCTAssertFalse(app.buttons["Budget options"].exists, "there is no separate options menu")
        let monthNote = app.buttons["Month Note"]
        XCTAssertTrue(monthNote.waitForExistence(timeout: 5))
        monthNote.tap()
        XCTAssertTrue(app.textViews["noteEditor"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testBudgetViewSheetOffersEveryDisplayOption() {
        let app = XCUIApplication()
        launchBudgetTab(app)
        openBudgetViewMenu(in: app)
        let style = app.buttons["budgetView.style"]
        XCTAssertTrue(style.waitForExistence(timeout: 5))
        XCTAssertLessThan(style.frame.minY, app.switches["budgetView.showOverview"].frame.minY,
                          "the Style dropdown should lead the sheet")

        let expectations: [(String, String, Bool, Bool)] = [
            ("Show Overview", "budgetView.showOverview", true, true),
            ("Show Budgeted", "budgetView.showBudgetedAmounts", true, true),
            ("Show Spent", "budgetView.showCompactSpentColumn", false, false),
            ("Group Totals", "budgetView.showGroupTotals", true, false),
            ("Status Filters", "budgetView.showBudgetCheckInStrip", true, true),
            ("Hide Spent", "budgetView.hideZeroBudgetCategories", false, true),
            ("Category Status Dots", "budgetView.showCategoryStatusDots", true, true),
            ("Budget Progress Bars", "budgetView.showBudgetProgressBars", false, true),
            ("Inverse Progress Bars", "budgetView.showInverseBudgetProgressBars", false, true),
            ("Overspent Badge", "budgetView.showOverspentBadge", true, true),
            ("Balance Pills", "budgetView.showBalancePills", true, true),
            ("Goal Icons", "budgetView.showGoalIcons", true, false),
            ("Hide Income Group", "budgetView.hideIncomeGroup", false, true),
        ]
        for (name, identifier, expectedValue, expectedEnabled) in expectations {
            let toggle = budgetViewToggle(app, identifier)
            XCTAssertEqual(isOn(toggle), expectedValue, "\(name) should have its seeded value")
            XCTAssertEqual(toggle.isEnabled, expectedEnabled, "\(name) should have its expected availability")
        }

        let picker = app.descendants(matching: .any)["categoryStatusColorPicker.unassigned"]
        for _ in 0..<8 where !picker.exists {
            app.swipeUp(velocity: .slow)
        }
        XCTAssertTrue(picker.waitForExistence(timeout: 5),
                      "Category status color pickers should appear below the display toggles")
        closeBudgetViewSheet(app)
    }

    @MainActor
    func testCategoryStatusDotsToggleControlsBudgetRows() {
        let app = XCUIApplication()
        launchBudgetTab(app)

        let statusDot = app.descendants(matching: .any)["categoryStatusDot"].firstMatch
        XCTAssertTrue(statusDot.waitForExistence(timeout: 10),
                      "The demo budget should start with visible category status dots")

        openBudgetViewMenu(in: app)
        let toggle = budgetViewToggle(app, "budgetView.showCategoryStatusDots")
        XCTAssertTrue(isOn(toggle), "Category Status Dots starts enabled")
        tapSwitch(toggle)
        closeBudgetViewSheet(app)

        XCTAssertTrue(statusDot.waitForNonExistence(timeout: 5),
                      "Turning Category Status Dots off should remove them from category rows")

        openBudgetViewMenu(in: app)
        let restore = budgetViewToggle(app, "budgetView.showCategoryStatusDots")
        XCTAssertFalse(isOn(restore), "Category Status Dots should now be disabled")
        tapSwitch(restore)
        closeBudgetViewSheet(app)

        XCTAssertTrue(statusDot.waitForExistence(timeout: 5),
                      "Turning Category Status Dots back on should restore them")
    }

    @MainActor
    func testBudgetProgressBarOptionsToggleFromBudgetViewSheet() {
        let app = XCUIApplication()
        launchBudgetTab(app)

        let progressBar = firstBudgetProgressBar(in: app)
        XCTAssertFalse(progressBar.exists, "Progress bars are seeded off")

        openBudgetViewMenu(in: app)
        let progress = budgetViewToggle(app, "budgetView.showBudgetProgressBars")
        XCTAssertFalse(isOn(progress))
        tapSwitch(progress)

        let inverse = budgetViewToggle(app, "budgetView.showInverseBudgetProgressBars")
        XCTAssertTrue(inverse.isEnabled)
        XCTAssertFalse(isOn(inverse))
        tapSwitch(inverse)
        closeBudgetViewSheet(app)
        XCTAssertTrue(progressBar.waitForExistence(timeout: 5),
                      "Enabling progress and inverse mode should restore category bars")

        openBudgetViewMenu(in: app)
        let enabledBars = budgetViewToggle(app, "budgetView.showBudgetProgressBars")
        XCTAssertTrue(isOn(enabledBars))
        tapSwitch(enabledBars)
        closeBudgetViewSheet(app)
        XCTAssertTrue(progressBar.waitForNonExistence(timeout: 5),
                      "Turning Budget Progress Bars off should remove them from category rows")

        openBudgetViewMenu(in: app)
        let inverseWithBarsOff = budgetViewToggle(app, "budgetView.showInverseBudgetProgressBars")
        XCTAssertTrue(inverseWithBarsOff.isEnabled, "The widgets' bars follow Inverse with the Budget tab's bars off")
        XCTAssertTrue(isOn(inverseWithBarsOff),
                      "Disabling progress bars should preserve the inverse preference")
        let restoredBars = budgetViewToggle(app, "budgetView.showBudgetProgressBars")
        tapSwitch(restoredBars)
        let restoredInverse = budgetViewToggle(app, "budgetView.showInverseBudgetProgressBars")
        XCTAssertTrue(restoredInverse.isEnabled)
        XCTAssertTrue(isOn(restoredInverse),
                      "Re-enabling progress bars should restore the inverse preference")
        tapSwitch(restoredInverse)
        let finalBars = budgetViewToggle(app, "budgetView.showBudgetProgressBars")
        tapSwitch(finalBars)
        closeBudgetViewSheet(app)
    }

    @MainActor
    func testOverspentBadgeAndHideIncomeGroupTogglesFromBudgetViewSheet() {
        let app = XCUIApplication()
        launchBudgetTab(app)

        let incomeHeader = app.descendants(matching: .any)["budget.incomeGroupHeader"]
        scrollUntilHittable(incomeHeader, in: app, maxSwipes: 20, velocity: .slow)
        XCTAssertTrue(incomeHeader.exists && incomeHeader.isHittable,
                      "The demo budget should display the Income group")

        openBudgetViewMenu(in: app)
        let overspentBadge = budgetViewToggle(app, "budgetView.showOverspentBadge")
        XCTAssertTrue(isOn(overspentBadge))
        tapSwitch(overspentBadge)
        XCTAssertFalse(isOn(overspentBadge), "Overspent Badge should be disabled")
        tapSwitch(overspentBadge)

        let hideIncome = budgetViewToggle(app, "budgetView.hideIncomeGroup")
        XCTAssertFalse(isOn(hideIncome))
        tapSwitch(hideIncome)
        closeBudgetViewSheet(app)
        XCTAssertTrue(incomeHeader.waitForNonExistence(timeout: 5),
                      "Hiding the Income group should remove it from the Budget screen")

        openBudgetViewMenu(in: app)
        let restoreIncome = budgetViewToggle(app, "budgetView.hideIncomeGroup")
        XCTAssertTrue(isOn(restoreIncome))
        tapSwitch(restoreIncome)
        closeBudgetViewSheet(app)
        scrollUntilHittable(incomeHeader, in: app, maxSwipes: 20, velocity: .slow)
        XCTAssertTrue(incomeHeader.exists && incomeHeader.isHittable,
                      "Turning Hide Income Group off should restore the Income group")
    }

    @MainActor
    func testBudgetViewSheetContainsCategoryStatusColorPickers() {
        let app = XCUIApplication()
        launchBudgetTab(app)
        openBudgetViewMenu(in: app)

        let navigationBar = app.navigationBars["Display Options"]
        XCTAssertTrue(navigationBar.waitForExistence(timeout: 5),
                      "Display options should open as one sheet")

        let pickerIds = ["unassigned", "funded", "spending", "spent", "overspent", "goalInProgress", "goalReached", "goalOverfunded"]
        for stateId in pickerIds {
            let picker = app.descendants(matching: .any)["categoryStatusColorPicker.\(stateId)"]
            for _ in 0..<8 where !picker.exists {
                app.swipeUp(velocity: .slow)
            }
            XCTAssertTrue(picker.waitForExistence(timeout: 5), "Color picker for \(stateId) not found")
            XCTAssertNotNil(picker.value, "Color picker \(stateId) should expose its selected color")
        }

        let resetButtons = app.buttons.matching(
            NSPredicate(format: "identifier BEGINSWITH 'categoryStatusColorReset.'")
        )
        for _ in 0..<8 where resetButtons.count < pickerIds.count {
            app.swipeUp(velocity: .slow)
        }
        XCTAssertEqual(resetButtons.count, pickerIds.count,
                       "All category status reset controls should be present")

        let infoButton = app.buttons["categoryStatusColorPickerInfo"]
        for _ in 0..<8 where !infoButton.isHittable {
            app.swipeUp(velocity: .slow)
        }
        XCTAssertTrue(infoButton.isHittable, "Color picker info button should be reachable")
        infoButton.tap()

        let infoAlert = app.alerts["Color picker"]
        XCTAssertTrue(infoAlert.waitForExistence(timeout: 5), "Color picker info alert not found")
        XCTAssertTrue(
            infoAlert.staticTexts["Picked color will be used for both category status dots and progress bars."].exists,
            "Color picker info message not found"
        )
        infoAlert.buttons["OK"].tap()
        closeBudgetViewSheet(app)
        XCTAssertTrue(budgetMoreButton(in: app).waitForExistence(timeout: 5),
                      "The sheet should return to the Budget screen")
    }

    @MainActor
    func testStyleChoiceChangesStyleAndKeepsCompactSettingsAvailable() {
        let app = XCUIApplication()
        launchBudgetTab(app)

        openBudgetViewMenu(in: app)
        chooseBudgetStyle("Compact", in: app)
        let spent = budgetViewToggle(app, "budgetView.showCompactSpentColumn")
        XCTAssertTrue(spent.isEnabled)
        XCTAssertFalse(isOn(spent), "launch argument seeds Show Spent off")
        let totals = budgetViewToggle(app, "budgetView.showGroupTotals")
        XCTAssertTrue(totals.isEnabled)
        XCTAssertTrue(isOn(totals), "launch argument seeds Group Totals on")
        XCTAssertFalse(app.buttons["Progress Indicators"].exists)
        closeBudgetViewSheet(app)

        openBudgetViewMenu(in: app)
        chooseBudgetStyle("Clean", in: app)
        let cleanOverview = budgetViewToggle(app, "budgetView.showOverview")
        XCTAssertTrue(isOn(cleanOverview))
        let cleanSpent = budgetViewToggle(app, "budgetView.showCompactSpentColumn")
        XCTAssertFalse(cleanSpent.isEnabled)
        let cleanTotals = budgetViewToggle(app, "budgetView.showGroupTotals")
        XCTAssertFalse(cleanTotals.isEnabled)
        XCTAssertFalse(app.buttons["Progress Indicators"].exists)
        closeBudgetViewSheet(app)
    }

    @MainActor
    func testGroupTotalsToggleChangesCompactGroupHeader() {
        let app = XCUIApplication()
        launchBudgetTab(app)

        openBudgetViewMenu(in: app)
        chooseBudgetStyle("Compact", in: app)
        closeBudgetViewSheet(app)

        let headerWithTotals = app.buttons.matching(
            NSPredicate(format: "label BEGINSWITH 'Essentials, expanded, budgeted '")
        ).firstMatch
        XCTAssertTrue(
            headerWithTotals.waitForExistence(timeout: 10),
            "Compact group headers should include totals when Group Totals is enabled"
        )

        openBudgetViewMenu(in: app)
        let totals = budgetViewToggle(app, "budgetView.showGroupTotals")
        XCTAssertTrue(isOn(totals), "Group Totals starts enabled")
        tapSwitch(totals)
        closeBudgetViewSheet(app)

        let headerWithoutTotals = app.buttons["Essentials, expanded"]
        XCTAssertTrue(
            headerWithoutTotals.waitForExistence(timeout: 10),
            "Turning Group Totals off should leave the group header visible"
        )
        XCTAssertTrue(
            headerWithTotals.waitForNonExistence(timeout: 5),
            "Turning Group Totals off should remove the totals from the group header"
        )

        openBudgetViewMenu(in: app)
        let restoreTotals = budgetViewToggle(app, "budgetView.showGroupTotals")
        XCTAssertFalse(isOn(restoreTotals), "Group Totals should now be disabled")
        tapSwitch(restoreTotals)
        closeBudgetViewSheet(app)
        XCTAssertTrue(
            headerWithTotals.waitForExistence(timeout: 5),
            "Turning Group Totals back on should restore the totals"
        )
    }

    @MainActor
    func testCleanOverviewTogglesFromBudgetViewSheet() {
        let app = XCUIApplication()
        launchBudgetTab(app)

        let topBox = app.otherElements["budget.topBox"]
        XCTAssertTrue(topBox.waitForExistence(timeout: 10), "the clean summary shows by default")

        openBudgetViewMenu(in: app)
        let overview = budgetViewToggle(app, "budgetView.showOverview")
        XCTAssertTrue(isOn(overview))
        tapSwitch(overview)
        closeBudgetViewSheet(app)
        XCTAssertTrue(topBox.waitForNonExistence(timeout: 5), "turning Show Overview off hides the summary")
        XCTAssertTrue(app.buttons["budget.readyToBudget"].waitForExistence(timeout: 5),
                      "with the overview hidden, a Ready to Budget row keeps the amount in view")

        app.terminate()
        app.launchArguments = [
            "-loadDemoData", "-budgetDisplayStyle", "clean",
            "-showCompactBudgetOverview", "YES", "-initialTab", "1",
        ]
        app.launch()
        let readyToBudget = app.buttons["budget.readyToBudget"]
        XCTAssertTrue(readyToBudget.waitForExistence(timeout: 10), "the hidden overview survives relaunch")
        XCTAssertFalse(topBox.exists)
        readyToBudget.tap()
        let closeSummary = app.buttons["Close Budget Summary"]
        XCTAssertTrue(closeSummary.waitForExistence(timeout: 5), "the row opens the budget summary")
        closeSummary.tap()

        openBudgetViewMenu(in: app)
        chooseBudgetStyle("Compact", in: app)
        let compactOverview = budgetViewToggle(app, "budgetView.showOverview")
        XCTAssertTrue(isOn(compactOverview), "Show Overview defaults on for Compact")
        closeBudgetViewSheet(app)

        openBudgetViewMenu(in: app)
        chooseBudgetStyle("Clean", in: app)
        let cleanOverview = budgetViewToggle(app, "budgetView.showOverview")
        XCTAssertFalse(isOn(cleanOverview), "Clean's hidden overview preference survives style changes")
        tapSwitch(cleanOverview)
        closeBudgetViewSheet(app)
        XCTAssertTrue(topBox.waitForExistence(timeout: 5), "turning it back on restores the summary")
        XCTAssertFalse(app.buttons["budget.readyToBudget"].exists)
    }

    @MainActor
    func testHiddenOverviewShowsOverbudgetedAmount() {
        let app = XCUIApplication()
        launchBudgetTab(app)

        let editGroceries = app.buttons["Edit budgeted amount for Groceries"].firstMatch
        XCTAssertTrue(editGroceries.waitForExistence(timeout: 10))
        editGroceries.tap()
        let amount = app.textFields.firstMatch
        XCTAssertTrue(amount.waitForExistence(timeout: 5))
        amount.tap()
        amount.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 20) + "10000000")
        app.buttons["Save"].tap()
        XCTAssertTrue(amount.waitForNonExistence(timeout: 5))

        openBudgetViewMenu(in: app)
        let overview = budgetViewToggle(app, "budgetView.showOverview")
        tapSwitch(overview)
        closeBudgetViewSheet(app)
        let row = app.buttons["budget.readyToBudget"]
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertTrue(row.label.hasPrefix("Overbudgeted,"), "negative funds must not read Ready to Budget")

        openBudgetViewMenu(in: app)
        let restoreOverview = budgetViewToggle(app, "budgetView.showOverview")
        tapSwitch(restoreOverview)
        closeBudgetViewSheet(app)
    }

    @MainActor
    func testHiddenTrackingOverviewHasNoReadyToBudgetRow() {
        let app = XCUIApplication()
        app.launchArguments = [
            "-loadDemoData", "-loadTrackingDemoData", "-budgetDisplayStyle", "clean",
            "-showCleanBudgetOverview", "NO", "-initialTab", "1",
        ]
        app.launch()

        XCTAssertTrue(app.buttons["Details for Groceries"].firstMatch.waitForExistence(timeout: 10))
        XCTAssertFalse(app.descendants(matching: .any)["budget.topBox"].exists)
        XCTAssertFalse(app.buttons["budget.readyToBudget"].exists,
                       "tracking budgets have no amount left to allocate")
    }

    @MainActor
    func testStatusFilterStripTogglesFromBudgetViewSheet() {
        let app = XCUIApplication()
        launchBudgetTab(app)

        let allChip = app.buttons["budgetFilter-all"]
        openBudgetViewMenu(in: app)
        let statusFilters = budgetViewToggle(app, "budgetView.showBudgetCheckInStrip")
        let startedShown = isOn(statusFilters)
        XCTAssertEqual(allChip.exists, startedShown,
                       "the strip's visibility should match the sheet toggle")

        tapSwitch(statusFilters)
        closeBudgetViewSheet(app)
        if startedShown {
            XCTAssertTrue(allChip.waitForNonExistence(timeout: 5),
                          "turning the toggle off should hide the strip")
        } else {
            XCTAssertTrue(allChip.waitForExistence(timeout: 5),
                          "turning the toggle on should show the strip")
        }

        openBudgetViewMenu(in: app)
        let toggled = budgetViewToggle(app, "budgetView.showBudgetCheckInStrip")
        tapSwitch(toggled)
        closeBudgetViewSheet(app)
        XCTAssertEqual(allChip.waitForExistence(timeout: 5), startedShown,
                       "toggling back should restore the original state")
    }

    @MainActor
    func testHideSpentCategoriesTogglesFromBudgetViewSheet() {
        let app = XCUIApplication()
        launchBudgetTab(app)

        let rentCategory = app.buttons["Details for Rent"].firstMatch
        XCTAssertTrue(
            rentCategory.waitForExistence(timeout: 10),
            "The demo's fully spent Rent category should start visible"
        )

        openBudgetViewMenu(in: app)
        let hideSpent = budgetViewToggle(app, "budgetView.hideZeroBudgetCategories")
        XCTAssertFalse(isOn(hideSpent), "Hide Spent Categories starts off")
        tapSwitch(hideSpent)
        closeBudgetViewSheet(app)
        XCTAssertTrue(
            rentCategory.waitForNonExistence(timeout: 5),
            "Enabling Hide Spent Categories should hide the fully spent Rent category"
        )

        openBudgetViewMenu(in: app)
        let enabled = budgetViewToggle(app, "budgetView.hideZeroBudgetCategories")
        XCTAssertTrue(isOn(enabled), "Hide Spent Categories should now be enabled")
        tapSwitch(enabled)
        closeBudgetViewSheet(app)
        XCTAssertTrue(
            rentCategory.waitForExistence(timeout: 5),
            "Disabling Hide Spent Categories should restore the fully spent Rent category"
        )
    }

    @MainActor
    func testBudgetedAmountsToggleControlsBudgetRows() {
        let app = XCUIApplication()
        launchBudgetTab(app)

        let budgetedCaption = app.buttons["Edit budgeted amount for Groceries"].firstMatch
        XCTAssertTrue(
            budgetedCaption.waitForExistence(timeout: 10),
            "The demo budget should start with visible Budgeted captions"
        )

        openBudgetViewMenu(in: app)
        let budgeted = budgetViewToggle(app, "budgetView.showBudgetedAmounts")
        tapSwitch(budgeted)
        closeBudgetViewSheet(app)
        XCTAssertTrue(
            budgetedCaption.waitForNonExistence(timeout: 5),
            "Turning Budgeted Amounts off should remove the caption from category rows"
        )
        XCTAssertTrue(
            app.buttons["Details for Groceries"].firstMatch.exists,
            "Hiding budgeted amounts must not hide the category itself"
        )

        openBudgetViewMenu(in: app)
        let restoreBudgeted = budgetViewToggle(app, "budgetView.showBudgetedAmounts")
        tapSwitch(restoreBudgeted)
        closeBudgetViewSheet(app)
        XCTAssertTrue(
            budgetedCaption.waitForExistence(timeout: 5),
            "Turning Budgeted Amounts back on should restore the caption"
        )
    }

    @MainActor
    func testArrowsStepOneMonthBackAndOn() {
        let app = XCUIApplication()
        launchBudgetTab(app)

        let month = app.buttons["budget.monthStepper"]
        XCTAssertTrue(month.waitForExistence(timeout: 10))
        let startingMonth = month.label

        app.buttons["budget.nextMonth"].tap()
        XCTAssertNotEqual(month.label, startingMonth, "the right arrow should leave the starting month")
        let nextMonth = month.label

        app.buttons["budget.previousMonth"].tap()
        XCTAssertEqual(month.label, startingMonth, "the left arrow should undo the right one")

        app.buttons["budget.previousMonth"].tap()
        XCTAssertNotEqual(month.label, startingMonth, "the left arrow should leave the starting month")
        XCTAssertNotEqual(month.label, nextMonth, "the arrows should go opposite ways")
        XCTAssertFalse(app.staticTexts["budget.monthPicker.year"].exists,
                       "the arrows should change the month without opening the picker")
    }

    @MainActor
    func testMonthPickerShowsYearAndTwelveMonthGrid() throws {
        let app = XCUIApplication()
        launchBudgetTab(app)

        let monthPicker = app.buttons["budget.monthStepper"]
        XCTAssertTrue(monthPicker.waitForExistence(timeout: 10))
        monthPicker.tap()

        let year = app.staticTexts["budget.monthPicker.year"]
        let previousYear = app.buttons["budget.monthPicker.previousYear"]
        let nextYear = app.buttons["budget.monthPicker.nextYear"]
        let months = app.buttons.matching(
            NSPredicate(format: "identifier BEGINSWITH %@", "budget.monthPicker.month.")
        )

        XCTAssertTrue(year.waitForExistence(timeout: 5))
        XCTAssertTrue(previousYear.exists)
        XCTAssertTrue(nextYear.exists)
        XCTAssertEqual(months.count, 12, "the picker should show all twelve months")
        XCTAssertFalse(app.buttons["budget.monthNote"].exists,
                       "month notes should no longer appear in the month picker")

        let startingYear = try XCTUnwrap(Int(year.label))
        nextYear.tap()
        XCTAssertEqual(Int(year.label), startingYear + 1)
        previousYear.tap()
        XCTAssertEqual(Int(year.label), startingYear)

        let january = app.buttons["budget.monthPicker.month.\(startingYear)-01"]
        XCTAssertTrue(january.waitForExistence(timeout: 5))
        let januaryTitle = january.label
        january.tap()

        XCTAssertTrue(app.buttons["budget.monthStepper"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.buttons["budget.monthStepper"].label, januaryTitle)
        XCTAssertTrue(
            year.waitForNonExistence(timeout: 5),
            "selecting a month should dismiss the picker"
        )

        openBudgetMoreMenu(in: app)
        XCTAssertFalse(app.buttons["Notes"].exists)
        XCTAssertTrue(app.buttons["Month Note"].waitForExistence(timeout: 5),
                      "month notes should be a direct action in the menu")
    }
}
