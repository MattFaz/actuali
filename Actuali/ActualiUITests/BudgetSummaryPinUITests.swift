import XCTest

/// The Budget summary bar is pinned outside the scrolling table (GH #155), so
/// it only moves when the header folds up. Any navigation bar that resizes with
/// the scroll — a large title stretching on overscroll, or collapsing on
/// scroll-up — therefore slides over it (GH #253). Assert the bar stays a fixed
/// height.
final class BudgetSummaryPinUITests: XCTestCase {
    @MainActor
    func testUncategorizedBarOffersGroceriesForWholeFoods() {
        let app = XCUIApplication()
        app.launchArguments = ["-loadDemoData", "-seedUncategorized", "-initialTab", "1", "-uncategorizedTapAction", "categoryPicker"]
        app.launch()

        let bar = app.descendants(matching: .any).matching(identifier: "budgetUncategorized").firstMatch
        XCTAssertTrue(bar.waitForExistence(timeout: 15))
        bar.tap()
        let row = app.descendants(matching: .any).matching(
            NSPredicate(format: "label CONTAINS 'Suggested category: Groceries'")
        ).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()

        let suggestion = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'categoryPicker.suggestion.'")).firstMatch
        XCTAssertTrue(suggestion.waitForExistence(timeout: 5))
        XCTAssertEqual(suggestion.label, "Groceries")
        suggestion.tap()
        XCTAssertTrue(app.staticTexts["All Categorized"].waitForExistence(timeout: 10))
    }

    @MainActor
    func testBudgetNavigationBarDoesNotResizeWithScrolling() {
        let app = XCUIApplication()
        // Pin the style: "Details for Groceries" is the Clean row's exact
        // label; Compact appends the category's status to it.
        app.launchArguments = ["-loadDemoData", "-budgetDisplayStyle", "clean"]
        app.launch()

        app.tabBars.buttons["Budget"].tap()

        let groceries = app.buttons["Details for Groceries"].firstMatch
        XCTAssertTrue(groceries.waitForExistence(timeout: 10),
                      "demo data should show the Essentials categories")

        let navBar = app.navigationBars.firstMatch
        XCTAssertTrue(navBar.waitForExistence(timeout: 10),
                      "the Budget tab should have a navigation bar")
        let restingHeight = navBar.frame.height

        app.swipeUp()
        XCTAssertEqual(navBar.frame.height, restingHeight, accuracy: 1,
                       "a collapsing large title drags the pinned summary up with it")

        app.swipeDown()
        XCTAssertEqual(navBar.frame.height, restingHeight, accuracy: 1,
                       "pulling to refresh must not stretch the bar over the summary")
    }

    /// Clean's header folds up with the scroll, down to Spent and To Budget.
    ///
    /// What folded away is checked by where it is: XCTest still finds a SwiftUI
    /// view that is hidden from accessibility, and calls one in sight not
    /// hittable once rows are scrolled under it.
    @MainActor
    func testCleanHeaderFoldsUpWhileScrolling() {
        let app = launchCleanWithUncategorized()
        let filters = app.buttons["budgetFilter-all"]
        let uncategorized = app.buttons["budgetUncategorized"]
        let summary = app.descendants(matching: .any)["budget.topBox"]
        XCTAssertTrue(uncategorized.waitForExistence(timeout: 15))
        let open = uncategorized.frame.minY
        let top = app.navigationBars.firstMatch.frame.maxY

        app.swipeUp()
        XCTAssertTrue(filters.waitForNonExistence(timeout: 5), "the filters should fold away")
        XCTAssertLessThanOrEqual(uncategorized.frame.maxY, top + 1, "the uncategorized row should fold away")
        XCTAssertLessThan(summary.staticTexts["Income"].frame.minY, top, "the top row should fold away")
        XCTAssertGreaterThan(summary.staticTexts["Spent"].frame.minY, top, "Spent should stay in sight")

        app.swipeDown()
        app.swipeDown()
        XCTAssertTrue(
            uncategorized.wait(for: \.frame.minY, toEqual: open, timeout: 5),
            "the header should open again at the top"
        )
        XCTAssertTrue(filters.isHittable)
        XCTAssertTrue(uncategorized.isHittable)

        // Let go part way, it opens again rather than staying half folded.
        let start = app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7))
        start.press(
            forDuration: 0.05,
            thenDragTo: start.withOffset(CGVector(dx: 0, dy: -50)),
            withVelocity: .slow,
            thenHoldForDuration: 0.3
        )
        XCTAssertTrue(
            uncategorized.wait(for: \.frame.minY, toEqual: open, timeout: 5),
            "the header should not stay half folded"
        )
    }

    /// Compact's folds up to its summary, which is a single row and stays.
    @MainActor
    func testCompactHeaderFoldsUpWhileScrolling() throws {
        guard #available(iOS 26, *) else {
            throw XCTSkip("Compact's header only folds on iOS 26 and later")
        }
        let app = launchWithUncategorized(style: "compact")
        let filters = app.buttons["budgetFilter-all"]
        let uncategorized = app.buttons["budgetUncategorized"]
        let summary = app.descendants(matching: .any)["compactBudgetOverview"]
        XCTAssertTrue(uncategorized.waitForExistence(timeout: 15))
        let open = uncategorized.frame.minY
        let top = app.navigationBars.firstMatch.frame.maxY

        app.swipeUp()
        XCTAssertTrue(filters.waitForNonExistence(timeout: 5), "the filters should fold away")
        XCTAssertLessThanOrEqual(uncategorized.frame.maxY, top + 1, "the uncategorized row should fold away")
        XCTAssertGreaterThanOrEqual(summary.frame.minY, top - 1, "the summary should stay in sight")
        XCTAssertLessThan(summary.frame.minY, open, "the summary should move up into their room")

        // Reordering keeps the header here, so it has to open for it.
        openBudgetMoreMenu(in: app)
        app.buttons["Reorder"].tap()
        XCTAssertTrue(app.buttons["Reorder Groceries"].waitForExistence(timeout: 5))
        XCTAssertEqual(uncategorized.frame.minY, open, accuracy: 1, "the header should be open while reordering")
        app.buttons["Done"].tap()
        XCTAssertTrue(app.buttons["Reorder Groceries"].waitForNonExistence(timeout: 5))
        app.swipeUp()
        XCTAssertTrue(filters.waitForNonExistence(timeout: 5), "it should still fold after reordering")

        app.swipeDown()
        app.swipeDown()
        XCTAssertTrue(
            uncategorized.wait(for: \.frame.minY, toEqual: open, timeout: 5),
            "the header should open again at the top"
        )
        XCTAssertTrue(filters.isHittable)
        XCTAssertTrue(uncategorized.isHittable)

        // Let go part way, it opens again rather than staying half folded.
        let start = app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7))
        start.press(
            forDuration: 0.05,
            thenDragTo: start.withOffset(CGVector(dx: 0, dy: -40)),
            withVelocity: .slow,
            thenHoldForDuration: 0.3
        )
        XCTAssertTrue(
            uncategorized.wait(for: \.frame.minY, toEqual: open, timeout: 5),
            "the header should not stay half folded"
        )
    }

    /// A screen opened from the header covers the table for a while, and
    /// reordering puts another list in its place, without the header.
    @MainActor
    func testCleanHeaderStillFoldsOnceTheTableIsBack() {
        let app = launchCleanWithUncategorized()
        let filters = app.buttons["budgetFilter-all"]
        let uncategorized = app.buttons["budgetUncategorized"]
        XCTAssertTrue(uncategorized.waitForExistence(timeout: 15))
        let open = uncategorized.frame.minY
        let month = app.buttons["budget.monthStepper"]
        let shownMonth = month.label

        uncategorized.tap()
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(filters.waitForExistence(timeout: 5))
        app.swipeUp()
        XCTAssertTrue(filters.waitForNonExistence(timeout: 5), "it should fold after a visit to another screen")
        app.swipeDown()
        app.swipeDown()
        XCTAssertTrue(filters.waitForExistence(timeout: 5))

        let firstGroup = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Essentials, ")).firstMatch
        for start in ["the top", "part way down"] {
            openBudgetMoreMenu(in: app)
            app.buttons["Reorder"].tap()
            let handle = app.buttons["Reorder Groceries"]
            XCTAssertTrue(handle.waitForExistence(timeout: 5))
            XCTAssertTrue(filters.waitForNonExistence(timeout: 5), "the header should be out of the way while reordering")
            XCTAssertLessThan(handle.frame.minY, open + 44, "the list should have the header's room")
            XCTAssertFalse(month.exists, "the order is the same in every month")
            XCTAssertTrue(app.navigationBars.staticTexts["Reorder"].exists, "a title should stand in for the month")
            // From the names: a drag from the handles would lift a row.
            let name = app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.5))
            name.press(forDuration: 0.05, thenDragTo: name.withOffset(CGVector(dx: -200, dy: 0)))
            app.buttons["Done"].tap()
            XCTAssertTrue(month.waitForExistence(timeout: 5), "the month should be back")
            XCTAssertEqual(month.label, shownMonth, "a swipe shouldn't change a month that isn't shown")
            XCTAssertTrue(
                uncategorized.wait(for: \.frame.minY, toEqual: open, timeout: 5),
                "the header should be back, and open"
            )
            XCTAssertTrue(firstGroup.isHittable, "the group at the top should be the first again")
            app.swipeUp()
            XCTAssertTrue(filters.waitForNonExistence(timeout: 5), "it should fold after reordering from \(start)")
            XCTAssertLessThan(uncategorized.frame.minY, open - 44)
            app.swipeUp()
            app.swipeUp()
        }
    }

    /// What is left is too short to scroll that far, so the header can't stay
    /// folded.
    @MainActor
    func testCollapsingTheGroupsOpensAFoldedHeader() {
        let app = launchCleanWithUncategorized(keepsGroupsExpanded: false)
        let filters = app.buttons["budgetFilter-all"]
        let uncategorized = app.buttons["budgetUncategorized"]
        XCTAssertTrue(uncategorized.waitForExistence(timeout: 15))
        let open = uncategorized.frame.minY
        // The app remembers them, also for the tests after this one.
        func expandAll() {
            openBudgetMoreMenu(in: app, submenu: "View")
            app.buttons["Expand All Groups"].tap()
        }
        if !app.buttons["Details for Groceries"].exists {
            expandAll()
            XCTAssertTrue(app.buttons["Details for Groceries"].waitForExistence(timeout: 5))
        }
        app.swipeUp()
        XCTAssertTrue(filters.waitForNonExistence(timeout: 5), "the header should be folded first")

        openBudgetMoreMenu(in: app, submenu: "View")
        app.buttons["Collapse All Groups"].tap()

        XCTAssertTrue(uncategorized.wait(for: \.frame.minY, toEqual: open, timeout: 5), "the header should open again")
        XCTAssertTrue(filters.isHittable)
        expandAll()
    }

    /// A filter in use decides what the table shows, so it doesn't fold away.
    @MainActor
    func testCleanHeaderKeepsAFilterInUse() {
        let app = launchCleanWithUncategorized()
        let uncategorized = app.buttons["budgetUncategorized"]
        XCTAssertTrue(uncategorized.waitForExistence(timeout: 15))
        let open = uncategorized.frame.minY

        let strip = app.scrollViews.firstMatch
        strip.swipeLeft()
        tapBudgetFilter(app, "onTrack")
        app.swipeUp()
        XCTAssertLessThan(uncategorized.frame.minY, open - 30, "the rest should still fold away")
        // On to the last groups, whose names then are out of sight at the top.
        app.swipeUp()
        app.swipeUp()
        // By position: XCTest takes the row scrolled under the strip for the
        // one that would get the tap.
        strip.swipeRight()
        strip.swipeRight()
        app.buttons["budgetFilter-all"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()

        XCTAssertTrue(
            uncategorized.wait(for: \.frame.minY, toEqual: open, timeout: 5),
            "clearing the filter should open the header"
        )
        XCTAssertTrue(uncategorized.isHittable)
        let firstGroup = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Essentials, ")).firstMatch
        XCTAssertTrue(firstGroup.isHittable, "the group at the top should be the first again")
    }

    @MainActor
    private func launchCleanWithUncategorized(keepsGroupsExpanded: Bool = true) -> XCUIApplication {
        launchWithUncategorized(style: "clean", keepsGroupsExpanded: keepsGroupsExpanded)
    }

    @MainActor
    private func launchWithUncategorized(style: String, keepsGroupsExpanded: Bool = true) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = [
            "-loadDemoData", "-seedUncategorized", "-initialTab", "1",
            "-budgetDisplayStyle", style,
            "-showBudgetCheckInStrip", "YES",
            "-showCleanBudgetOverview", "YES",
            "-showCompactBudgetOverview", "YES",
            "-showBudgetedAmounts", "YES",
        ] + (keepsGroupsExpanded ? ["-collapsedBudgetGroups", ""] : [])
        app.launch()
        return app
    }

    /// The rows showed through the pinned group name (GH #1040).
    @MainActor
    func testCleanHeaderHidesTheRowsUnderIt() throws {
        if #available(iOS 26, *) {
            throw XCTSkip("Clean only pins a group name before iOS 26")
        }
        let app = XCUIApplication()
        app.launchArguments = [
            "-loadDemoData", "-initialTab", "1", "-budgetDisplayStyle", "clean",
            "-collapsedBudgetGroups", "",
        ]
        app.launch()

        let groupName = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Essentials, '")).firstMatch
        XCTAssertTrue(groupName.waitForExistence(timeout: 10))
        let row = app.buttons["Details for Internet"].firstMatch
        let rowY = row.frame.minY

        let start = app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7))
        // Past where the header folds: until then no row goes under it.
        start.press(
            forDuration: 0.05,
            thenDragTo: start.withOffset(CGVector(dx: 0, dy: -180)),
            withVelocity: .slow,
            thenHoldForDuration: 0.3
        )
        // A few stops, so that names and amounts pass under the strip and not
        // only the space between them.
        for stop in 1...4 {
            start.press(
                forDuration: 0.05,
                thenDragTo: start.withOffset(CGVector(dx: 0, dy: -30)),
                withVelocity: .slow,
                thenHoldForDuration: 0.3
            )
            XCTAssertLessThanOrEqual(try colorSpread(alongBottomOf: groupName), 2, "rows show through the header at stop \(stop)")
        }
        XCTAssertLessThan(row.frame.minY, rowY - 30, "the category rows should scroll")
    }

    /// Under the glass summary a pinned group name is bare text over the rows that
    /// pass (GH #1040), so it goes along with its own. They fade out behind the
    /// summary rather than come back between it and the month.
    @MainActor
    func testCleanRowsAndTheirGroupNameGoUnderTheSummary() throws {
        try assertRowsAndTheirGroupNameGoUnderTheSummary(style: "clean", summaryID: "budget.topBox")
    }

    @MainActor
    func testCompactRowsAndTheirGroupNameGoUnderTheSummary() throws {
        try assertRowsAndTheirGroupNameGoUnderTheSummary(style: "compact", summaryID: "compactBudgetOverview")
    }

    @MainActor
    private func assertRowsAndTheirGroupNameGoUnderTheSummary(style: String, summaryID: String) throws {
        guard #available(iOS 26, *) else {
            throw XCTSkip("the summary is glass on iOS 26 and later")
        }
        func button(_ label: String, in app: XCUIApplication) -> XCUIElement {
            app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", label)).firstMatch
        }
        let app = launchWithUncategorized(style: style)
        let summary = app.descendants(matching: .any)[summaryID]
        let groupName = button("Essentials, ", in: app)
        XCTAssertTrue(groupName.waitForExistence(timeout: 15))
        let row = button("Details for Utilities", in: app)
        let toRow = row.frame.minY - groupName.frame.minY

        // Past where the header folds: until then no row goes under it.
        drag(app, by: -240)
        XCTAssertEqual(row.frame.minY - groupName.frame.minY, toRow, accuracy: 1, "the name should stay with its rows")
        XCTAssertLessThan(groupName.frame.minY, summary.frame.maxY, "the name should go under the summary")
        // A few stops, so that names and amounts pass and not only the space
        // between them.
        // Folded, the glass starts right under the bar in Compact and 8 pt lower in
        // Clean. The bar's own buttons end 10 pt above its bottom.
        let barBottom = app.navigationBars.firstMatch.frame.maxY
        var spreads: [Int] = []
        for _ in 1...4 {
            drag(app, by: -20)
            try spreads.append(colorSpread(aboveSummaryFrom: barBottom - 7, in: app))
        }
        XCTAssertLessThanOrEqual(try XCTUnwrap(spreads.max()), 90, "rows don't fade out above the summary: \(spreads)")
        // Behind a solid header there is no more than a soft edge.
        XCTAssertGreaterThan(try XCTUnwrap(spreads.max()), 6, "the glass has nothing to show: \(spreads)")

        // A tap on the summary is not for what is right behind it, and works in
        // the open.
        func tap(x: CGFloat, y: CGFloat) {
            app.windows.firstMatch.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: x, dy: y))
                .tap()
        }
        let edit = button("Edit budgeted amount for Utilities", in: app)
        let glass = barBottom + 20
        drag(app, by: glass - edit.frame.midY)
        XCTAssertEqual(edit.frame.midY, glass, accuracy: 12, "the row should be behind the summary")
        tap(x: edit.frame.maxX - 6, y: edit.frame.midY)
        XCTAssertFalse(app.textFields.firstMatch.waitForExistence(timeout: 2), "the tap went through the glass")
        drag(app, by: glass - groupName.frame.midY)
        XCTAssertEqual(groupName.frame.midY, glass, accuracy: 12, "the name should be behind the summary")
        tap(x: app.frame.width / 3, y: groupName.frame.midY)
        XCTAssertFalse(button("Essentials, collapsed", in: app).waitForExistence(timeout: 2), "the tap went through the glass")
        tap(x: edit.frame.maxX - 6, y: edit.frame.midY)
        XCTAssertTrue(app.textFields.firstMatch.waitForExistence(timeout: 5), "the same tap should work in the open")
    }

    /// With a filter in use the filters stay above the summary, and rows would be
    /// in the way around them, however faint.
    @MainActor
    func testRowsStayHiddenAroundFiltersInUse() throws {
        guard #available(iOS 26, *) else {
            throw XCTSkip("the summary is glass on iOS 26 and later")
        }
        for style in ["clean", "compact"] {
            let app = launchWithUncategorized(style: style)
            let all = app.buttons["budgetFilter-all"]
            XCTAssertTrue(all.waitForExistence(timeout: 15))
            // By position: on iOS 26 the first scroll view is the table. Again if
            // needed, as the simulator can lose the first swipe after a launch.
            let onTrack = app.buttons["budgetFilter-onTrack"]
            let strip = app.windows.firstMatch.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: app.frame.maxX - 40, dy: all.frame.midY))
            for _ in 1...3 where onTrack.frame.maxX > app.frame.maxX {
                strip.press(forDuration: 0.05, thenDragTo: strip.withOffset(CGVector(dx: -300, dy: 0)))
            }
            tapBudgetFilter(app, "onTrack")
            // Just below the filters, which are 32 pt high.
            let gap = all.frame.midY + 23
            drag(app, by: -240)
            var spreads: [Int] = []
            for _ in 1...4 {
                drag(app, by: -20)
                try spreads.append(colorSpread(aboveSummaryFrom: gap, in: app))
            }
            let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Details for Groceries'")).firstMatch
            XCTAssertLessThan(row.frame.minY, gap, "rows should have gone past the filters in \(style)")
            XCTAssertLessThanOrEqual(try XCTUnwrap(spreads.max()), 4, "rows show above the summary in \(style): \(spreads)")
        }
    }

    /// Scrolls the table and lets go at rest.
    @MainActor
    private func drag(_ app: XCUIApplication, by distance: CGFloat) {
        let start = app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7))
        // The first 10 pt go to recognizing it.
        start.press(
            forDuration: 0.05,
            thenDragTo: start.withOffset(CGVector(dx: 0, dy: distance + (distance < 0 ? -10 : 10))),
            withVelocity: .slow,
            thenHoldForDuration: 0.3
        )
    }

    /// iOS drew a line under the month when Compact's filters were right below it.
    @MainActor
    func testCompactHasNoLineAboveTheFilters() throws {
        guard #available(iOS 26, *) else {
            throw XCTSkip("only iOS 26 and later draw a scroll edge effect")
        }
        let app = XCUIApplication()
        app.launchArguments = [
            "-loadDemoData", "-initialTab", "1", "-budgetDisplayStyle", "compact",
            "-showBudgetCheckInStrip", "YES",
        ]
        app.launch()
        XCTAssertTrue(app.buttons["budgetFilter-all"].waitForExistence(timeout: 15))
        XCTAssertLessThanOrEqual(try colorSpread(besideBottomOf: app.navigationBars.firstMatch, in: app), 2)

        openBudgetMoreMenu(in: app)
        app.buttons["Reorder"].tap()
        XCTAssertTrue(app.buttons["Done"].waitForExistence(timeout: 5))
        XCTAssertLessThanOrEqual(try colorSpread(besideBottomOf: app.navigationBars.firstMatch, in: app), 2, "in Reorder")
    }

    /// The color spread in the left margin around the bottom of a bar, clear of
    /// its buttons and of what is under it. Between rows of pixels, as a line is:
    /// a see-through header is a step or two uneven from pixel to pixel.
    @MainActor
    private func colorSpread(besideBottomOf bar: XCUIElement, in app: XCUIApplication) throws -> Int {
        let bottom = bar.frame.maxY
        let image = try XCTUnwrap(app.screenshot().image.cgImage)
        let scale = CGFloat(image.width) / app.frame.width
        let crop = try XCTUnwrap(image.cropping(to: CGRect(
            x: 0,
            y: (bottom - 4) * scale,
            width: 8 * scale,
            height: 8 * scale
        )))
        let gray = try grayscale(crop)
        let rows = stride(from: 0, to: gray.count, by: crop.width).map { start in
            gray[start..<start + crop.width].reduce(0) { $0 + Int($1) } / crop.width
        }
        return try XCTUnwrap(rows.max()) - XCTUnwrap(rows.min())
    }

    /// The color spread along the bottom of a group's header, below its text.
    @MainActor
    private func colorSpread(alongBottomOf header: XCUIElement) throws -> Int {
        let image = try XCTUnwrap(header.screenshot().image.cgImage)
        return try colorSpread(in: XCTUnwrap(image.cropping(to: CGRect(
            x: 0,
            y: image.height * 7 / 8,
            width: image.width,
            height: image.height / 10
        ))))
    }

    /// The color spread from left to right in the gap above the summary, as rows
    /// give and the shadow around the glass doesn't. Not placed by the summary's own
    /// frame: on iOS 26 that is the one around its texts, with the folded ones.
    @MainActor
    private func colorSpread(aboveSummaryFrom top: CGFloat, in app: XCUIApplication) throws -> Int {
        let image = try XCTUnwrap(app.screenshot().image.cgImage)
        let scale = CGFloat(image.width) / app.frame.width
        let crop = try XCTUnwrap(image.cropping(to: CGRect(
            x: 0,
            y: top * scale,
            width: app.frame.width * scale,
            height: 5 * scale
        )))
        let gray = try grayscale(crop)
        let spreads = try stride(from: 0, to: gray.count, by: crop.width).map { start in
            let pixels = gray[start..<start + crop.width]
            return try Int(XCTUnwrap(pixels.max())) - Int(XCTUnwrap(pixels.min()))
        }
        return try XCTUnwrap(spreads.max())
    }

    /// How far apart the darkest and lightest pixels are, 0 to 255.
    private func colorSpread(in crop: CGImage) throws -> Int {
        let gray = try grayscale(crop)
        return try Int(XCTUnwrap(gray.max())) - Int(XCTUnwrap(gray.min()))
    }

    private func grayscale(_ crop: CGImage) throws -> [UInt8] {
        var gray = [UInt8](repeating: 0, count: crop.width * crop.height)
        let context = try XCTUnwrap(CGContext(
            data: &gray,
            width: crop.width,
            height: crop.height,
            bitsPerComponent: 8,
            bytesPerRow: crop.width,
            space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ))
        context.draw(crop, in: CGRect(x: 0, y: 0, width: crop.width, height: crop.height))
        return gray
    }

    @MainActor
    func testMonthStepperStaysReachableAfterScrolling() {
        let app = XCUIApplication()
        app.launchArguments = ["-loadDemoData"]
        app.launch()

        app.tabBars.buttons["Budget"].tap()

        let monthStepper = app.buttons["budget.monthStepper"]
        XCTAssertTrue(monthStepper.waitForExistence(timeout: 10),
                      "the month picker lives in the pinned header")

        app.swipeUp()
        XCTAssertTrue(monthStepper.isHittable,
                      "the pinned header keeps the month picker tappable while scrolled")
    }

    @MainActor
    func testMonthStepperIsCenteredInTheHeader() {
        let app = XCUIApplication()
        app.launchArguments = ["-loadDemoData", "-initialTab", "1"]
        app.launch()

        assertMonthStepperIsCentered(app)
    }

    @MainActor
    func testLocalizedMonthStepperStaysCenteredAtLargerTextSizes() {
        for language in ["de", "pt-BR"] {
            for size in ["UICTContentSizeCategoryL", "UICTContentSizeCategoryXXXL"] {
                let app = XCUIApplication()
                app.launchArguments = [
                    "-loadDemoData", "-initialTab", "1",
                    "-AppleLanguages", "(\(language))", "-AppleLocale", language,
                    "-UIPreferredContentSizeCategoryName", size,
                ]
                app.launch()

                assertMonthStepperIsCentered(app)
                app.terminate()
            }
        }
    }

    @MainActor private func assertMonthStepperIsCentered(_ app: XCUIApplication) {
        let header = app.buttons["budget.monthStepper"]
        XCTAssertTrue(header.waitForExistence(timeout: 10))
        XCTAssertTrue(header.isHittable)
        XCTAssertEqual(header.frame.midX, app.windows.firstMatch.frame.midX, accuracy: 2)
        let navBar = app.navigationBars.firstMatch
        XCTAssertGreaterThanOrEqual(header.frame.minY, navBar.frame.minY - 1)
        XCTAssertLessThanOrEqual(header.frame.maxY, navBar.frame.maxY + 1)
        XCTAssertFalse(navBar.staticTexts["Budget"].exists)
        XCTAssertLessThanOrEqual(app.buttons["budget.switchBudget"].frame.maxX, header.frame.minX)
        // By position, as its label follows the language.
        XCTAssertTrue(navBar.buttons.allElementsBoundByIndex.contains { $0.frame.minX >= header.frame.maxX },
                      "the More menu sits in the corner, after the month")

        let restingFrame = header.frame
        app.swipeUp()
        XCTAssertEqual(header.frame, restingFrame, "the month picker must stay pinned while scrolling")
        XCTAssertTrue(header.isHittable)
    }

    @MainActor
    func testTopBoxInsetsMatchBetweenBudgetAndAccounts() {
        let app = XCUIApplication()
        app.launchArguments = [
            "-loadDemoData",
            "-budgetDisplayStyle", "clean",
            "-showCompactBudgetOverview", "YES",
            "-showCleanBudgetOverview", "YES",
            // The status strip now sits above the summary in both styles, so
            // hide it here: this test measures the summary cards themselves.
            "-showBudgetCheckInStrip", "NO",
            "-initialTab", "1",
        ]
        app.launch()

        app.tabBars.buttons["Budget"].tap()
        let budgetBox = app.descendants(matching: .any)
            .matching(identifier: "budget.topBox")
            .firstMatch
        XCTAssertTrue(budgetBox.waitForExistence(timeout: 10),
                      "the clean budget summary should be visible")
        let budgetNavBar = app.navigationBars.firstMatch
        XCTAssertTrue(budgetNavBar.exists)
        var budgetFrame = budgetBox.frame
        if #available(iOS 27.0, *) {} else if #available(iOS 26.0, *) {
            // On iOS 26 a Liquid Glass card reports the frame of what's inside
            // it, not its own padding (16 pt a side, 8 pt plus the summary's own
            // 4 pt above and below), so put it back to compare card edges.
            budgetFrame = budgetFrame.insetBy(dx: -16, dy: -12)
        }
        let budgetWindow = app.windows.firstMatch.frame
        let monthHeader = app.descendants(matching: .any)["budget.monthStepper"]
        XCTAssertTrue(monthHeader.exists)
        let budgetTopGap = budgetFrame.minY - budgetNavBar.frame.maxY
        let budgetLeadingInset = budgetFrame.minX - budgetWindow.minX
        let budgetTrailingInset = budgetWindow.maxX - budgetFrame.maxX

        app.tabBars.buttons["Accounts"].tap()
        let accountsBox = app.descendants(matching: .any)
            .matching(identifier: "accounts.topBox")
            .firstMatch
        XCTAssertTrue(accountsBox.waitForExistence(timeout: 10),
                      "the accounts summary should be visible")
        let accountsNavBar = app.navigationBars.firstMatch
        XCTAssertTrue(accountsNavBar.exists)
        let accountsFrame = accountsBox.frame
        let accountsWindow = app.windows.firstMatch.frame

        XCTAssertEqual(accountsFrame.minY - accountsNavBar.frame.maxY,
                       budgetTopGap, accuracy: 2,
                       "the first summary should have the same toolbar gap")
        XCTAssertEqual(accountsFrame.minX - accountsWindow.minX,
                       budgetLeadingInset, accuracy: 2,
                       "the summary boxes should share a leading inset")
        XCTAssertEqual(accountsWindow.maxX - accountsFrame.maxX,
                       budgetTrailingInset, accuracy: 2,
                       "the summary boxes should share a trailing inset")
    }

    /// The uncategorized bar sits above the pinned summary. With the status
    /// strip hidden the bar is the top surface, so it keeps the standardized
    /// 8 pt top gutter; `testStatusStripKeepsTheTopGutter` covers the default
    /// layout where the strip is on top. Demo data is fully categorized
    /// on-budget, so `-seedUncategorized` seeds the transaction that makes the
    /// bar render — no other test in the suite can see it.
    @MainActor
    func testUncategorizedBarSitsAboveTheSummary() {
        let app = XCUIApplication()
        app.launchArguments = [
            "-loadDemoData",
            "-budgetDisplayStyle", "clean",
            "-seedUncategorized",
            "-showCleanBudgetOverview", "YES",
            // The status strip sits above the bar (GH #546); hide it so the
            // bar is the top surface whose gutter this test measures.
            "-showBudgetCheckInStrip", "NO",
        ]
        app.launch()

        app.tabBars.buttons["Budget"].tap()

        let bar = app.descendants(matching: .any)
            .matching(identifier: "budgetUncategorized").firstMatch
        XCTAssertTrue(bar.waitForExistence(timeout: 10),
                      "the seeded uncategorized transaction should render the bar")
        let box = app.descendants(matching: .any)
            .matching(identifier: "budget.topBox").firstMatch
        XCTAssertTrue(box.waitForExistence(timeout: 10),
                      "the clean summary should render below the bar")

        XCTAssertLessThanOrEqual(bar.frame.maxY, box.frame.minY,
                                 "the uncategorized bar must stay above the pinned summary")
        let navBar = app.navigationBars.firstMatch
        XCTAssertTrue(navBar.exists)
        XCTAssertEqual(bar.frame.minY - navBar.frame.maxY, 8, accuracy: 2,
                       "the bar must keep the standardized top gutter (TopBoxLayout.verticalContentMargin)")
    }

    /// The status strip is shown by default and has been the top surface
    /// since GH #546, so it keeps the same 8 pt top gutter as every other
    /// top box.
    @MainActor
    func testStatusStripKeepsTheTopGutter() {
        let app = XCUIApplication()
        app.launchArguments = [
            "-loadDemoData",
            "-budgetDisplayStyle", "clean",
            "-showBudgetCheckInStrip", "YES",
        ]
        app.launch()

        app.tabBars.buttons["Budget"].tap()

        let chip = app.buttons["budgetFilter-all"]
        XCTAssertTrue(chip.waitForExistence(timeout: 10),
                      "the status strip should be the top surface")
        let navBar = app.navigationBars.firstMatch
        XCTAssertTrue(navBar.exists)
        XCTAssertEqual(chip.frame.minY - navBar.frame.maxY, 8, accuracy: 2,
                       "the strip must keep the standardized top gutter (TopBoxLayout.verticalContentMargin)")
    }
}
