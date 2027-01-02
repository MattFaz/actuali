import XCTest

/// PWA-style budget table (actios-yif1): group rows collapse and re-expand
/// their categories, and the collapsed state survives leaving the tab.
final class BudgetGroupCollapseUITests: XCTestCase {
    @MainActor
    func testGroupRowCollapsesAndExpandsCategories() {
        let app = XCUIApplication()
        app.launchArguments = ["-loadDemoData", "-initialTab", "1", "-budgetDisplayStyle", "clean"]
        app.launch()

        app.tabBars.buttons["Budget"].tap()

        let groceries = app.buttons.matching(
            NSPredicate(format: "label BEGINSWITH %@", "Details for Groceries")
        ).firstMatch
        let anyEssentialsHeader = groupHeader("Essentials, ", in: app)
        XCTAssertTrue(anyEssentialsHeader.waitForExistence(timeout: 10))
        if anyEssentialsHeader.label.contains("collapsed") {
            anyEssentialsHeader.tap()
        }

        let expandedHeader = groupHeader("Essentials, expanded", in: app)
        XCTAssertTrue(expandedHeader.waitForExistence(timeout: 10))
        XCTAssertTrue(groceries.waitForExistence(timeout: 10),
                      "expanding Essentials should restore its category rows")
        expandedHeader.tap()

        // Collapsing hides the group's category rows but keeps the totals row.
        let collapsedHeader = groupHeader("Essentials, collapsed", in: app)
        XCTAssertTrue(collapsedHeader.waitForExistence(timeout: 10))
        XCTAssertFalse(groceries.exists,
                       "collapsing Essentials should hide its categories")

        collapsedHeader.tap()
        XCTAssertTrue(groceries.waitForExistence(timeout: 10),
                      "expanding Essentials should restore its categories")
    }

    @MainActor
    func testCleanIncomingHeaderTogglesWhilePushingTheCurrentOne() throws {
        if #available(iOS 26, *) {
            throw XCTSkip("Clean only pins a group name before iOS 26")
        }
        assertIncomingHeaderToggles(displayStyle: "clean")
    }

    @MainActor
    func testCompactIncomingHeaderTogglesWhilePushingTheCurrentOne() throws {
        if #available(iOS 26, *) {
            throw XCTSkip("Compact only pins a group header before iOS 26")
        }
        assertIncomingHeaderToggles(displayStyle: "compact")
    }

    /// Scrolls until the second group's header is part way into the top bar,
    /// where the bar draws it, and taps the part still below the bar.
    @MainActor
    private func assertIncomingHeaderToggles(displayStyle: String) {
        let app = XCUIApplication()
        app.launchArguments = ["-loadDemoData", "-initialTab", "1", "-budgetDisplayStyle", displayStyle]
        app.launch()
        app.tabBars.buttons["Budget"].tap()

        let current = groupHeader("Essentials, ", in: app)
        XCTAssertTrue(current.waitForExistence(timeout: 10))
        // Another test may have left the groups collapsed, too short to scroll.
        openBudgetMoreMenu(in: app, submenu: "View")
        app.buttons["Expand All Groups"].tap()
        XCTAssertTrue(groupHeader("Essentials, expanded", in: app).waitForExistence(timeout: 5))
        let incoming = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Transport, "))
        let window = app.windows.firstMatch
        let start = window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.8))
        // Clean's header folds up first, so the bar ends higher from then on.
        start.press(
            forDuration: 0.02,
            thenDragTo: start.withOffset(CGVector(dx: 0, dy: -200)),
            withVelocity: 150,
            thenHoldForDuration: 0.5
        )
        let barBottom = current.frame.maxY
        var top = incoming.firstMatch.frame.minY
        for _ in 0..<5 where abs(top - (barBottom - 20)) > 8 {
            // The first 10 pt of a drag go to recognizing it.
            let distance = top - (barBottom - 20)
            start.press(
                forDuration: 0.02,
                thenDragTo: start.withOffset(CGVector(dx: 0, dy: -distance + (distance > 0 ? -10 : 10))),
                withVelocity: 150,
                thenHoldForDuration: 0.5
            )
            top = incoming.firstMatch.frame.minY
        }
        XCTAssertEqual(top, barBottom - 20, accuracy: 8, "the header should be part way into the bar")

        window.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: window.frame.width * 0.4, dy: barBottom + 12))
            .tap()
        XCTAssertTrue(
            groupHeader("Transport, collapsed", in: app).waitForExistence(timeout: 5),
            "tapping the incoming header should toggle its group"
        )
    }

    @MainActor
    func testCleanMoreMenuCollapsesAndExpandsAllGroups() {
        assertMoreMenuCollapsesAndExpandsAllGroups(displayStyle: "clean")
    }

    @MainActor
    func testCompactMoreMenuCollapsesAndExpandsAllGroups() {
        assertMoreMenuCollapsesAndExpandsAllGroups(displayStyle: "compact")
    }

    @MainActor
    private func assertMoreMenuCollapsesAndExpandsAllGroups(displayStyle: String) {
        let app = XCUIApplication()
        app.launchArguments = ["-loadDemoData", "-initialTab", "1", "-budgetDisplayStyle", displayStyle]
        app.launch()
        app.tabBars.buttons["Budget"].tap()

        let groceries = app.buttons.matching(
            NSPredicate(format: "label BEGINSWITH %@", "Details for Groceries")
        ).firstMatch
        let anyEssentialsHeader = groupHeader("Essentials, ", in: app)
        XCTAssertTrue(anyEssentialsHeader.waitForExistence(timeout: 10))
        if anyEssentialsHeader.label.contains("collapsed") {
            anyEssentialsHeader.tap()
        }
        let expandedEssentials = groupHeader("Essentials, expanded", in: app)
        XCTAssertTrue(expandedEssentials.waitForExistence(timeout: 10))
        XCTAssertTrue(groceries.waitForExistence(timeout: 10),
                      "expanding Essentials should restore its category rows")

        openBudgetMoreMenu(in: app, submenu: "View")
        let collapseAll = app.buttons["Collapse All Groups"]
        XCTAssertTrue(collapseAll.waitForExistence(timeout: 5),
                      "View should offer Collapse All Groups")
        collapseAll.tap()

        XCTAssertTrue(groupHeader("Essentials, collapsed", in: app).waitForExistence(timeout: 10))
        XCTAssertTrue(groupHeader("Lifestyle, collapsed", in: app).waitForExistence(timeout: 10),
                      "Collapse All Groups should collapse every displayed group")
        XCTAssertFalse(groceries.exists, "Collapse All Groups should hide category rows")

        openBudgetMoreMenu(in: app, submenu: "View")
        let expandAll = app.buttons["Expand All Groups"]
        XCTAssertTrue(expandAll.waitForExistence(timeout: 5),
                      "View should offer Expand All Groups")
        expandAll.tap()

        XCTAssertTrue(groupHeader("Essentials, expanded", in: app).waitForExistence(timeout: 10))
        XCTAssertTrue(groupHeader("Transport, expanded", in: app).waitForExistence(timeout: 10),
                      "Expand All Groups should expand every displayed group")
        XCTAssertTrue(groceries.waitForExistence(timeout: 10),
                      "Expand All Groups should restore category rows")

        expandedEssentials.press(forDuration: 1)
        XCTAssertFalse(app.buttons["Collapse All Groups"].exists,
                       "group-header long-press menus should not offer the global collapse action")
        XCTAssertFalse(app.buttons["Expand All Groups"].exists,
                       "group-header long-press menus should not offer the global expand action")
    }

    @MainActor
    func testCompactGroupContextMenuHidesAndShowsExpenseGroup() {
        let app = XCUIApplication()
        app.launchArguments = [
            "-loadDemoData", "-budgetDisplayStyle", "compact",
            "-showHiddenCategories", "NO", "-initialTab", "1",
        ]
        app.launch()

        let essentials = app.buttons.matching(
            NSPredicate(format: "label BEGINSWITH %@", "Essentials, ")
        ).firstMatch
        XCTAssertTrue(essentials.waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["Options for Essentials"].exists)

        let expanded = app.buttons.matching(
            NSPredicate(format: "label BEGINSWITH %@", "Essentials, expanded")
        ).firstMatch
        let collapsed = app.buttons.matching(
            NSPredicate(format: "label BEGINSWITH %@", "Essentials, collapsed")
        ).firstMatch
        if collapsed.exists {
            collapsed.tap()
        }
        XCTAssertTrue(expanded.waitForExistence(timeout: 5))
        expanded.tap()
        XCTAssertTrue(collapsed.waitForExistence(timeout: 5))
        collapsed.tap()
        XCTAssertTrue(expanded.waitForExistence(timeout: 5))

        setGroupHidden(true, app: app, group: essentials)
        XCTAssertTrue(essentials.waitForNonExistence(timeout: 5))

        openBudgetMoreMenu(in: app, submenu: "View")
        let showHidden = app.buttons["Show Hidden Categories"]
        XCTAssertTrue(showHidden.waitForExistence(timeout: 5))
        showHidden.tap()
        XCTAssertTrue(essentials.waitForExistence(timeout: 5))

        setGroupHidden(false, app: app, group: essentials)

        openBudgetMoreMenu(in: app, submenu: "View")
        XCTAssertTrue(showHidden.waitForExistence(timeout: 5))
        showHidden.tap()
        XCTAssertTrue(essentials.waitForExistence(timeout: 5),
                      "the group should remain visible after hidden categories are turned off")
    }

    @MainActor
    func testCompactGroupTemplateActionsRunAndDisappearWhenHidden() {
        assertGroupTemplateActions(displayStyle: "compact")
    }

    @MainActor
    func testCleanGroupTemplateActionsRunAndDisappearWhenHidden() {
        assertGroupTemplateActions(displayStyle: "clean")
    }

    @MainActor
    private func assertGroupTemplateActions(displayStyle: String) {
        let app = XCUIApplication()
        app.launchArguments = [
            "-loadDemoData", "-demoGoalTemplatesEnabled", "-budgetDisplayStyle", displayStyle,
            "-showHiddenCategories", "YES", "-initialTab", "4",
        ]
        app.launch()
        app.tabBars.buttons["Budget"].tap()

        let group = app.buttons.matching(
            NSPredicate(format: "label BEGINSWITH %@", "Essentials, ")
        ).firstMatch
        XCTAssertTrue(group.waitForExistence(timeout: 10))
        let wasCollapsed = group.label.contains("collapsed")
        for title in ["Apply Budget Template", "Overwrite with Budget Template"] {
            group.press(forDuration: 1)
            let action = app.buttons[title]
            XCTAssertTrue(action.waitForExistence(timeout: 5))
            XCTAssertEqual(group.label.contains("collapsed"), wasCollapsed)
            action.tap()
            let result = app.alerts["Templates Applied"]
            XCTAssertTrue(result.waitForExistence(timeout: 10),
                          "the group action must reach the template runner")
            result.buttons["OK"].tap()
        }

        group.press(forDuration: 1)
        let hide = app.buttons["Hide Group"]
        XCTAssertTrue(hide.waitForExistence(timeout: 5))
        hide.tap()
        group.press(forDuration: 1)
        let show = app.buttons["Show Group"]
        XCTAssertTrue(show.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Apply Budget Template"].exists)
        XCTAssertFalse(app.buttons["Overwrite with Budget Template"].exists)
        show.tap()
    }

    @MainActor
    func testCompactGroupHeaderStaysPinnedBeforeIOS26() {
        let app = XCUIApplication()
        app.launchArguments = [
            "-loadDemoData", "-budgetDisplayStyle", "compact",
            "-hideZeroBudgetCategories", "NO", "-showCompactBudgetOverview", "NO",
            "-showBudgetCheckInStrip", "NO", "-initialTab", "1",
            // Another test may have left the groups collapsed, too short to scroll.
            "-collapsedBudgetGroups", "",
        ]
        app.launch()

        let essentials = app.buttons.matching(
            NSPredicate(format: "label BEGINSWITH %@", "Essentials, ")
        ).firstMatch
        XCTAssertTrue(essentials.waitForExistence(timeout: 10))
        XCTAssertEqual(
            essentials.frame.minX,
            app.frame.minX,
            accuracy: 1,
            "the compact section header should not inherit List's default inset"
        )
        XCTAssertEqual(
            essentials.frame.maxX,
            app.frame.maxX,
            accuracy: 1,
            "the compact section header should remain edge-to-edge"
        )

        let category = app.buttons.matching(
            NSPredicate(format: "label BEGINSWITH %@", "Details for Internet")
        ).firstMatch
        XCTAssertTrue(category.waitForExistence(timeout: 10))

        let headerY = essentials.frame.minY
        let rowY = category.frame.minY
        let start = app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7))
        // The simulator can lose the first short drag after a launch.
        for _ in 1...3 where category.frame.minY == rowY {
            // Stop before lifting so momentum cannot scroll past the entire group.
            start.press(
                forDuration: 0.05,
                thenDragTo: start.withOffset(CGVector(dx: 0, dy: -70)),
                withVelocity: .slow,
                thenHoldForDuration: 0.2
            )
        }

        let headerTravel = headerY - essentials.frame.minY
        let rowTravel = rowY - category.frame.minY
        XCTAssertGreaterThan(rowTravel, 30, "the category rows should scroll")
        if #available(iOS 26, *) {
            XCTAssertEqual(headerTravel, rowTravel, accuracy: 1, "the group header should go along with its rows")
            return
        }
        XCTAssertGreaterThan(
            rowTravel,
            headerTravel + 30,
            "the category row should continue under the pinned compact group header"
        )
    }

    @MainActor
    func testCleanExpenseGroupCanBeRenamed() throws {
        try assertGroupCanBeRenamed(
            displayStyle: "clean",
            from: "Essentials",
            to: "Core Spending"
        )
    }

    @MainActor
    func testCompactExpenseGroupCanBeRenamed() throws {
        try assertGroupCanBeRenamed(
            displayStyle: "compact",
            from: "Essentials",
            to: "Core Spending"
        )
    }

    @MainActor
    func testCompactIncomeGroupCanBeRenamed() throws {
        try assertGroupCanBeRenamed(
            displayStyle: "compact",
            from: "Income",
            to: "Earnings"
        )
    }

    @MainActor
    private func assertGroupCanBeRenamed(
        displayStyle: String,
        from oldName: String,
        to newName: String
    ) throws {
        let app = XCUIApplication()
        app.launchArguments = [
            "-loadDemoData", "-budgetDisplayStyle", displayStyle, "-initialTab", "1",
        ]
        app.launch()

        let header = app.buttons.matching(
            NSPredicate(format: "label BEGINSWITH %@", "\(oldName), ")
        ).firstMatch
        for _ in 0..<20 where !header.isHittable {
            app.swipeUp(velocity: .slow)
        }
        XCTAssertTrue(header.isHittable, "\(oldName) group should be reachable")

        header.press(forDuration: 1)

        let rename = app.descendants(matching: .any)["Rename Group"].firstMatch
        XCTAssertTrue(rename.waitForExistence(timeout: 5))
        rename.tap()

        let field = app.textFields["categoryGroupEditor.name"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: oldName.count))
        field.typeText("  \(newName)  ")
        app.buttons["Save"].tap()
        XCTAssertTrue(field.waitForNonExistence(timeout: 10))

        let renamedHeader = app.buttons.matching(
            NSPredicate(format: "label BEGINSWITH %@", "\(newName), ")
        ).firstMatch
        for _ in 0..<20 where !renamedHeader.isHittable {
            app.swipeUp(velocity: .slow)
        }
        XCTAssertTrue(renamedHeader.isHittable, "the trimmed group name should be visible")
    }

    @MainActor
    private func setGroupHidden(
        _ hidden: Bool,
        app: XCUIApplication,
        group: XCUIElement
    ) {
        let wasCollapsed = group.label.contains("collapsed")

        group.press(forDuration: 1)
        XCTAssertEqual(
            group.label.contains("collapsed"),
            wasCollapsed,
            "revealing a group action must not toggle its collapse state"
        )
        XCTAssertFalse(app.buttons["Apply Budget Template"].exists,
                       "template actions must be absent when templates are off")
        XCTAssertFalse(app.buttons["Overwrite with Budget Template"].exists)
        let action = app.buttons[hidden ? "Hide Group" : "Show Group"].firstMatch
        XCTAssertTrue(action.waitForExistence(timeout: 5))
        action.tap()
    }

    @MainActor
    func testCompactIncomeGroupHasNoHideAction() {
        let app = XCUIApplication()
        app.launchArguments = [
            "-loadDemoData", "-budgetDisplayStyle", "compact", "-initialTab", "1",
        ]
        app.launch()

        let income = app.buttons.matching(
            NSPredicate(format: "label BEGINSWITH %@", "Income, ")
        ).firstMatch
        for _ in 0..<20 where !income.waitForExistence(timeout: 1) {
            app.swipeUp(velocity: .slow)
        }
        XCTAssertTrue(income.waitForExistence(timeout: 5))

        income.press(forDuration: 1)
        XCTAssertTrue(app.buttons["Rename Group"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Apply Budget Template"].exists)
        XCTAssertFalse(app.buttons["Overwrite with Budget Template"].exists)
        XCTAssertFalse(app.buttons["Hide Group"].waitForExistence(timeout: 2),
                       "the Income group must not offer a hide action")
    }

    @MainActor
    func testIncomeGroupMatchesCollapseBehaviorInCleanStyle() throws {
        try assertIncomeGroupCollapses(displayStyle: "clean")
    }

    @MainActor
    func testIncomeGroupMatchesCollapseBehaviorInCompactStyle() throws {
        try assertIncomeGroupCollapses(displayStyle: "compact")
    }

    @MainActor
    private func assertIncomeGroupCollapses(displayStyle: String) throws {
        let app = XCUIApplication()
        app.launchArguments = [
            "-loadDemoData", "-budgetDisplayStyle", displayStyle, "-initialTab", "1",
        ]
        app.launch()

        let firstGroup = app.buttons.matching(
            NSPredicate(format: "label BEGINSWITH 'Essentials, '")
        ).firstMatch
        XCTAssertTrue(firstGroup.waitForExistence(timeout: 10),
                      "demo data should load before scrolling to the income group")

        let incomeGroupName = "Income"
        let anyHeader = app.buttons.matching(
            NSPredicate(format: "label BEGINSWITH %@", "\(incomeGroupName), ")
        ).firstMatch
        let expandedHeader = app.buttons.matching(
            NSPredicate(format: "label BEGINSWITH %@", "\(incomeGroupName), expanded")
        ).firstMatch
        let collapsedHeader = app.buttons.matching(
            NSPredicate(format: "label BEGINSWITH %@", "\(incomeGroupName), collapsed")
        ).firstMatch
        let salary = app.buttons["All transactions for Salary"]

        // Scroll until hittable, not just present: collapse state persists
        // across launches, and a collapsed header that only exists at the
        // bottom edge would be skipped by the tap below.
        var scrollsLeft = 20
        while !(anyHeader.waitForExistence(timeout: 2) && anyHeader.isHittable), scrollsLeft > 0 {
            app.swipeUp(velocity: .slow)
            scrollsLeft -= 1
        }
        XCTAssertTrue(anyHeader.isHittable, "the income group header should be reachable")
        if collapsedHeader.isHittable {
            collapsedHeader.tap()
        }

        XCTAssertTrue(expandedHeader.waitForExistence(timeout: 10))
        XCTAssertTrue(salary.waitForExistence(timeout: 10))
        expandedHeader.tap()

        XCTAssertTrue(collapsedHeader.waitForExistence(timeout: 10))
        XCTAssertFalse(salary.exists, "collapsing Income should hide its categories")
    }

    /// Clean expense headers append the group balance to the label, so
    /// match on the name-and-state prefix.
    @MainActor
    private func groupHeader(_ label: String, in app: XCUIApplication) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", label)).firstMatch
    }
}
