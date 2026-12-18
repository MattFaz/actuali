import XCTest

final class ReportDetailRangeUITests: XCTestCase {
    @MainActor
    func testRecurringChargesCreateScheduleForIdentifiedCharge() {
        let app = XCUIApplication()
        app.launchArguments = ["-loadDemoData", "-initialTab", "3", "-llm.enabled", "NO"]
        app.launch()
        let open = app.buttons["reports.subscriptions"]
        XCTAssertTrue(open.waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["askActuali.open"].exists)
        XCTAssertEqual(open.label, "Recurring Charges")
        open.tap()
        XCTAssertTrue(app.navigationBars["Recurring Charges"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["subscriptions.totalScope"].waitForExistence(timeout: 10))
        // Netflix has a schedule in the demo budget; Comcast doesn't, so it is identified, and listed once.
        let scheduled = NSPredicate(format: "identifier BEGINSWITH 'subscriptions.charge.'")
        let identified = NSPredicate(format: "identifier BEGINSWITH 'recurring.identified.'")
        XCTAssertEqual(app.descendants(matching: .any).matching(scheduled).count, 2)
        XCTAssertTrue(app.staticTexts["Netflix"].exists)
        XCTAssertEqual(app.staticTexts.matching(identifier: "Comcast").count, 1)
        let comcast = app.descendants(matching: .any).matching(identified).containing(.staticText, identifier: "Comcast").firstMatch
        comcast.tap()
        // Inside the expanded row, whose identifier its children share, so find it by its label.
        let create = app.buttons["Create Schedule"]
        XCTAssertTrue(create.waitForExistence(timeout: 5))
        create.tap()
        // Once scheduled, Comcast moves to the scheduled list.
        let moved = expectation(for: NSPredicate(format: "count == 3"), evaluatedWith: app.descendants(matching: .any).matching(scheduled))
        wait(for: [moved], timeout: 10)
        XCTAssertEqual(app.staticTexts.matching(identifier: "Comcast").count, 1)
    }

    @MainActor
    func testExpandedReportsRequireConsentBeforeSending() {
        let app = XCUIApplication()
        app.launchArguments = ["-loadDemoData", "-initialTab", "3", "-shakeToHideBalances", "YES", "-llm.enabled", "YES",
                               "-llm.provider", "openAICompatible", "-llm.custom.baseURL", "https://example.invalid/v1",
                               "-llm.model.openAICompatible", "test-model"]
        app.launch()
        let chat = app.buttons["askActuali.open"]
        XCTAssertTrue(chat.waitForExistence(timeout: 12))
        chat.tap()
        let question = app.textFields["askActuali.question"]
        XCTAssertTrue(question.waitForExistence(timeout: 10))
        question.tap()
        // The suggested total works locally even with a configured, unreachable provider.
        typeSearchText("How much did I spend last month?", in: question)
        app.buttons["askActuali.send"].tap()
        XCTAssertTrue(app.buttons["askActuali.sources.0"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["reportConsent.send"].exists)
        question.tap()
        typeSearchText("Why did spending jump?", in: question)
        app.buttons["askActuali.send"].tap()
        let send = app.buttons["reportConsent.send"]
        XCTAssertTrue(send.waitForExistence(timeout: 5))
        let toggle = app.switches["reportConsent.reportPayees"].firstMatch
        XCTAssertTrue(toggle.exists)
        app.buttons["Cancel"].tap()
        XCTAssertTrue(question.waitForExistence(timeout: 5))
        XCTAssertEqual(question.value as? String, "Why did spending jump?")
        app.buttons["askActuali.done"].tap()
        app.buttons["reports.monthlyReview"].tap()
        let generate = app.buttons["monthlyReview.generate"]
        XCTAssertTrue(generate.waitForExistence(timeout: 10))
        generate.tap()
        XCTAssertTrue(send.waitForExistence(timeout: 5))
        app.buttons["Cancel"].tap()
        XCTAssertTrue(generate.waitForExistence(timeout: 5))
    }

    @MainActor
    func testMonthlyReviewOpensAlongsideAskActuali() {
        let app = XCUIApplication()
        app.launchArguments = ["-loadDemoData", "-initialTab", "3", "-llm.enabled", "YES"]
        app.launch()
        let open = app.buttons["reports.monthlyReview"]
        XCTAssertTrue(open.waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["askActuali.open"].exists)
        open.tap()
        let expenses = app.buttons["monthlyReview.expenses"]
        XCTAssertTrue(expenses.waitForExistence(timeout: 10))
        expenses.tap()
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'transactionRow.'")).firstMatch.waitForExistence(timeout: 5))
    }

    @MainActor
    func testAskActualiShowsSourcesForSpendingFollowUp() {
        let app = XCUIApplication()
        app.launchArguments = ["-loadDemoData", "-initialTab", "3", "-shakeToHideBalances", "YES", "-llm.enabled", "YES", "-llm.provider", "openAICompatible", "-llm.custom.baseURL", ""]
        app.launch()

        let open = app.buttons["askActuali.open"]
        XCTAssertTrue(open.waitForExistence(timeout: 10))
        open.tap()
        let question = app.textFields["askActuali.question"]
        XCTAssertTrue(question.waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["askActuali.mode"].exists)
        question.tap()
        // Only a full month reliably contains groceries on the first two days of a month.
        typeSearchText("How much did I spend on groceries last month?\n", in: question)
        let fullMonth = app.buttons["askActuali.sources.0"]
        XCTAssertTrue(fullMonth.waitForExistence(timeout: 5))
        fullMonth.tap()
        let source = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH 'askActuali.source.'")
        ).firstMatch
        XCTAssertTrue(source.waitForExistence(timeout: 5))
        fullMonth.tap()
        typeSearchText("Compare last month and this months grocery spend", in: question)
        app.buttons["askActuali.send"].tap()
        XCTAssertTrue(app.buttons["askActuali.sources.1"].waitForExistence(timeout: 5))
    }

    /// Picking a range covers the report with placeholders while it loads.
    /// The page's title and the picker are not part of the report.
    @MainActor
    func testPickingARangeKeepsTheTitleAndThePicker() {
        let app = XCUIApplication()
        app.launchArguments = ["-loadDemoData", "-initialTab", "3", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()

        let card = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'reportCard.' AND label CONTAINS 'Net Worth'"))
            .firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 10))
        card.tap()

        let range = app.buttons["reportDetail.range.3M"]
        XCTAssertTrue(range.waitForExistence(timeout: 5))
        let title = app.navigationBars.firstMatch.identifier
        XCTAssertFalse(title.isEmpty)

        range.tap()
        XCTAssertTrue(app.navigationBars[title].staticTexts[title].exists)
        XCTAssertTrue(range.isSelected)
        XCTAssertTrue(app.buttons["reportDetail.range.Saved"].isHittable)
        // The report comes back once the range has loaded.
        XCTAssertTrue(app.descendants(matching: .any)["reportDetail.readout"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.navigationBars[title].staticTexts[title].exists)

        // Scrubbing pins an interval; the readout's corner clears it.
        let clear = app.buttons["reportDetail.clearSelection"]
        XCTAssertFalse(clear.exists)
        // The chart sits right under the readout, whatever the screen size.
        let readout = app.descendants(matching: .any)["reportDetail.readout"]
        let chartLeft = readout.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 1)).withOffset(CGVector(dx: 60, dy: 120))
        chartLeft.press(forDuration: 0.3, thenDragTo: chartLeft.withOffset(CGVector(dx: 120, dy: 0)))
        XCTAssertTrue(clear.waitForExistence(timeout: 3))
        clear.tap()
        XCTAssertFalse(clear.exists)
    }
}
