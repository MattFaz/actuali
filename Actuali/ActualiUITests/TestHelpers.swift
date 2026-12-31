import XCTest

extension XCTestCase {
    /// Retry a missed tap only while its expected result is absent, so a
    /// successful toggle cannot be flipped back while its menu dismisses.
    @MainActor
    func tapControl(_ control: XCUIElement, until changed: () -> Bool) {
        let inner = control.switches.firstMatch
        let target = inner.exists ? inner : control
        XCTAssertTrue(target.wait(for: \.isHittable, toEqual: true, timeout: 5))
        for _ in 0..<3 {
            target.tap()
            if changed() {
                return
            }
        }
        XCTFail("Control did not update after tapping \(control.label)")
    }

    /// Whether the Quick Add button is a tab: from iOS 27 in a compact window,
    /// so not on an iPad or an unfolded iPhone Duo. Elsewhere it floats over
    /// the page.
    @MainActor
    func quickAddIsInTabBar(in app: XCUIApplication) -> Bool {
        if #available(iOS 27.0, *) {
            app.windows.firstMatch.horizontalSizeClass == .compact
        } else {
            false
        }
    }

    /// The Quick Add button. As a tab it goes by its label, because iOS drops
    /// a tab's identifier once a screen is pushed, and not through `tabBars`,
    /// which leaves out the side bar of a folded iPhone Duo.
    @MainActor
    func quickAddButton(in app: XCUIApplication) -> XCUIElement {
        app.buttons[quickAddIsInTabBar(in: app) ? "Add Transaction" : "quickAdd.button"].firstMatch
    }

    /// Tap the Quick Add button on the current page and wait for the entry
    /// sheet, which carries no title, so its close button marks it.
    @MainActor
    func openAddTransactionSheet(in app: XCUIApplication) {
        let addButton = quickAddButton(in: app)
        XCTAssertTrue(addButton.waitForExistence(timeout: 10), "Quick Add button not found")
        addButton.tap()
        XCTAssertTrue(app.buttons["addTransaction.close"].waitForExistence(timeout: 10),
                      "add sheet did not present")
    }

    /// The Budget tab's More menu button. Looked up in the navigation bar,
    /// because the tab bar has a More of its own.
    @MainActor
    func budgetMoreButton(in app: XCUIApplication) -> XCUIElement {
        app.navigationBars.buttons["More"]
    }

    /// Open the Budget tab's More menu, and one of its submenus if named.
    /// Match the items by label: iOS 27 drops identifiers on menu items.
    @MainActor
    func openBudgetMoreMenu(in app: XCUIApplication, submenu: String? = nil) {
        let more = budgetMoreButton(in: app)
        XCTAssertTrue(more.waitForExistence(timeout: 10), "the Budget tab should show a More menu")
        more.tap()
        let view = app.buttons["View"]
        if !view.waitForExistence(timeout: 5) {
            // The menu occasionally misses the first tap on a cold launch.
            more.tap()
        }
        XCTAssertTrue(view.waitForExistence(timeout: 5), "the More menu should open")
        if let submenu {
            app.buttons[submenu].tap()
        }
    }

    /// Open the display options from the Budget tab's More menu.
    @MainActor
    func openBudgetViewMenu(in app: XCUIApplication) {
        app.tabBars.buttons["Budget"].tap()
        openBudgetMoreMenu(in: app, submenu: "View")
        let displayOptions = app.buttons["Display Options"]
        XCTAssertTrue(displayOptions.waitForExistence(timeout: 5), "View should offer Display Options")
        displayOptions.tap()
        XCTAssertTrue(app.navigationBars["Display Options"].waitForExistence(timeout: 5))
    }

    @MainActor
    func chooseBudgetStyle(_ style: String, in app: XCUIApplication) {
        let picker = app.buttons["budgetView.style"]
        XCTAssertTrue(picker.waitForExistence(timeout: 5), "Display options should lead with the Style dropdown")
        picker.tap()
        let option = app.buttons[style]
        XCTAssertTrue(option.waitForExistence(timeout: 5), "the Style dropdown should offer \(style)")
        option.tap()
    }

    /// Tap a status chip in the Budget tab's check-in strip.
    ///
    /// The strip scrolls horizontally and holds more chips than fit on a
    /// phone, so a chip can exist while sitting off-screen — `tap()` alone
    /// fails on those. Walk the strip until the chip is reachable.
    @MainActor
    func tapBudgetFilter(_ app: XCUIApplication, _ filter: String) {
        let chip = app.buttons["budgetFilter-\(filter)"]
        XCTAssertTrue(chip.waitForExistence(timeout: 10),
                      "\(filter) filter chip missing from the check-in strip")
        guard !chip.isHittable else {
            chip.tap()
            return
        }
        let strip = app.scrollViews.firstMatch
        for _ in 0..<5 where !chip.isHittable {
            strip.swipeLeft()
        }
        for _ in 0..<10 where !chip.isHittable {
            strip.swipeRight()
        }
        XCTAssertTrue(chip.isHittable, "\(filter) filter chip not reachable in the strip")
        chip.tap()
    }

    /// Scroll the budget table up until `element` can be tapped or pressed.
    ///
    /// Rows below the fold report `isHittable == false`, so `tap()` and
    /// `press(forDuration:)` fail on them without a scroll first. A slow
    /// swipe suits a long list that glides on after the gesture: it can't
    /// carry the element past the top unseen.
    @MainActor
    func scrollUntilHittable(
        _ element: XCUIElement,
        in app: XCUIApplication,
        maxSwipes: Int = 12,
        velocity: XCUIGestureVelocity = .default
    ) {
        var swipesLeft = maxSwipes
        while !element.isHittable, swipesLeft > 0 {
            app.swipeUp(velocity: velocity)
            swipesLeft -= 1
        }
    }

    /// The drawn copy of a duplicated element. A zero-frame copy must never
    /// reach `isHittable`: that raises "Activation point invalid". When no
    /// copy is hittable (a row mid-drag or under a pinned header), the first
    /// drawn copy is the only stable frame to compare.
    @MainActor
    func onScreenCopy(_ query: XCUIElementQuery) -> XCUIElement? {
        let drawn = query.allElementsBoundByIndex.filter { !$0.frame.isEmpty }
        return drawn.first(where: \.isHittable) ?? drawn.first
    }

    /// Replace a text field's contents. iOS 27 drops keyboard focus during a
    /// long delete run, and iOS 18 does not select on a double tap, so select
    /// and replace first, then fall back to clearing and retyping.
    @MainActor
    func replaceText(_ text: String, in field: XCUIElement) {
        func holds() -> Bool {
            let value = (field.value as? String) ?? ""
            return text.isEmpty
                ? (value.isEmpty || value == field.placeholderValue)
                : value == text
        }
        field.tap()
        let current = (field.value as? String) ?? ""
        let startsEmpty = current.isEmpty || current == field.placeholderValue
        if !startsEmpty {
            field.tap(withNumberOfTaps: 2, numberOfTouches: 1)
        }
        field.typeText(text.isEmpty ? XCUIKeyboardKey.delete.rawValue : text)
        if !holds() {
            func cleared() -> Bool {
                let value = (field.value as? String) ?? ""
                return value.isEmpty || value == field.placeholderValue
            }
            field.tap()
            field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 40))
            // A caret in the middle leaves the suffix behind. Move it past the
            // text and clear again before retyping.
            if !cleared() {
                field.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
                field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 40))
            }
            if !text.isEmpty {
                field.typeText(text)
            }
        }
        XCTAssertTrue(holds(), "the field did not receive the new text")
    }

    /// The budget month button's label `offset` months from now, e.g.
    /// "September 2026" — the same "MMMM yyyy" text the app renders.
    func monthTitle(offset: Int) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "MMMM yyyy"
        let date = Calendar.current.date(byAdding: .month, value: offset, to: Date()) ?? Date()
        return formatter.string(from: date)
    }
}
