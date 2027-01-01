import XCTest

final class SettingsNavigationUITests: XCTestCase {
    @MainActor
    private func assertExpectedContent(for destination: String, in app: XCUIApplication) {
        let content: XCUIElement
        switch destination {
        case "Connection & Data":
            content = app.textFields["Server URL"]
        case "Transactions & Automation":
            content = app.switches["Conventional Amount Entry"]
        case "Notifications":
            content = app.switches["notifications.newTransactionAlerts"]
            XCTAssertTrue(
                app.switches["notifications.creditCardDueReminders"].waitForExistence(timeout: 5),
                "Credit Card Due Reminders should be available alongside transaction alerts"
            )
            XCTAssertTrue(
                app.switches["notifications.shortcutTransactionConfirmation"].waitForExistence(timeout: 5),
                "Shortcut Transaction Confirmation should be available in Notifications"
            )
        case "Display":
            content = app.buttons.matching(
                NSPredicate(format: "label BEGINSWITH 'Currency'")
            ).firstMatch
            XCTAssertTrue(
                app.switches["displaySettings.hideDecimalPlaces"].waitForExistence(timeout: 5),
                "Hide Decimal Places should live under Display → Amount Formatting"
            )
        case "Privacy":
            content = app.switches["Hide Balances"]
            // Wait for the screen first, or the absence check can pass early.
            XCTAssertTrue(content.waitForExistence(timeout: 5))
            XCTAssertFalse(
                app.switches["Hide Decimal Places"].exists,
                "Hide Decimal Places should no longer appear in Privacy"
            )
        case "Scheduled Transactions":
            // The demo budget ships Rent and Netflix schedules. Assert on the
            // row rather than the "Search schedules" field: with a non-empty
            // list iOS 26 collapses the search bar into a nav-bar glyph, so
            // no SearchField element exists to match.
            content = app.buttons.matching(
                NSPredicate(format: "label BEGINSWITH 'Rent'")
            ).firstMatch
        case "Rules":
            // The demo budget ships a rules table with rules in it, so
            // RulesListView shows the list with its Add Rule toolbar button
            // instead of the no-rules-table placeholder.
            content = app.buttons["Add Rule"]
        case "Bank Sync":
            // The hub lists the providers; the setup fields live one screen
            // deeper. UI tests run on the simulator, where FinanceKit reports
            // no Wallet data, so the Wallet provider row must not be offered.
            content = app.descendants(matching: .any)["bankSync.provider.simpleFIN"]
            XCTAssertFalse(
                app.descendants(matching: .any)["bankSync.provider.appleWallet"].exists,
                "Apple Wallet provider offered where FinanceKit has no data"
            )
        case "History":
            content = app.staticTexts["No History Yet"]
        case "Support & Diagnostic":
            content = app.descendants(matching: .any)["support.discord"]
        default:
            XCTFail("No representative content assertion for \(destination)")
            return
        }

        XCTAssertTrue(
            content.waitForExistence(timeout: 5),
            "\(destination) opened without its expected content"
        )
    }

    @MainActor
    func testBillScanOnlyAppearsOnBlankSchedule() {
        let app = XCUIApplication()
        app.launchArguments = ["-loadDemoData", "-initialTab", "4"]
        app.launch()

        let schedules = rowOnHub("Scheduled Transactions", in: app)
        XCTAssertTrue(schedules.waitForExistence(timeout: 5))
        schedules.tap()
        let add = app.buttons["Add Schedule"]
        XCTAssertTrue(add.waitForExistence(timeout: 5))
        add.tap()
        let photo = app.descendants(matching: .any)["billScan.choosePhoto"].firstMatch
        XCTAssertTrue(photo.waitForExistence(timeout: 5))
        let automatic = app.switches["Automatically Add Transaction"].firstMatch
        scrollUntilHittable(automatic, in: app)
        tapControl(automatic) { automatic.value as? String == "1" }

        // Swiping down at the top of the form dismisses the sheet.
        for _ in 0..<6 {
            if photo.isHittable {
                break
            }
            app.swipeDown()
        }
        XCTAssertTrue(photo.isHittable)
        let payee = app.textFields["Payee"]
        payee.tap()
        payee.typeText("River Energy")
        XCTAssertTrue(photo.waitForNonExistence(timeout: 5))
    }

    @MainActor
    func testPayeeCleanupReviewCanBeCancelled() {
        let app = XCUIApplication()
        app.launchArguments = ["-loadDemoData", "-seedPayeeCleanup", "-initialTab", "4"]
        app.launch()
        let settings = rowOnHub("Transactions & Automation", in: app)
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        settings.tap()
        let link = app.buttons["transactionAutomation.payeeCleanup"].firstMatch
        scrollUntilHittable(link, in: app)
        link.tap()
        let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'payeeCleanup.review.'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        row.tap()
        XCTAssertTrue(app.buttons["payeeCleanup.saveLocal"].waitForExistence(timeout: 5))
        app.buttons["Cancel"].firstMatch.tap()
        XCTAssertTrue(row.waitForExistence(timeout: 5))

        let reviewed = app.buttons[row.identifier]
        row.tap()
        app.buttons["payeeCleanup.saveLocal"].tap()
        XCTAssertTrue(reviewed.waitForNonExistence(timeout: 8))
        XCTAssertTrue(row.waitForExistence(timeout: 5))
    }

    @MainActor
    func testSmartInboxOpensReview() {
        let app = XCUIApplication()
        app.launchArguments = ["-loadDemoData", "-initialTab", "4"]
        app.launch()
        let inbox = rowOnHub("Smart Inbox", in: app)
        XCTAssertTrue(inbox.waitForExistence(timeout: 5))
        inbox.tap()
        let review = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'smartInbox.review.'")).firstMatch
        XCTAssertTrue(review.waitForExistence(timeout: 8))
        review.tap()
        XCTAssertTrue(app.buttons["Save"].waitForExistence(timeout: 5))
    }

    /// The AI features are opt-in: off, the app shows none of them, and on,
    /// the user still picks the provider.
    @MainActor
    func testAIFeaturesFollowTheSwitchAndNameNoProvider() {
        let app = XCUIApplication()
        // No provider, whatever an earlier run on this simulator picked. The
        // switch can't be set here: an argument would override the tap.
        app.launchArguments = ["-loadDemoData", "-initialTab", "4", "-llm.provider", ""]
        app.launch()
        let settings = rowOnHub("AI Assistant", in: app)
        XCTAssertTrue(settings.waitForExistence(timeout: 8))
        settings.tap()
        let toggle = app.switches["aiAssistant.enabled"].firstMatch
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        if toggle.value as? String == "1" {
            tapControl(toggle) { toggle.value as? String == "0" }
        }
        let provider = app.descendants(matching: .any)["aiAssistant.provider"].firstMatch
        let feature = app.buttons["aiAssistant.feature.askActuali"]
        let ask = app.buttons["askActuali.open"]
        XCTAssertFalse(provider.exists)
        XCTAssertFalse(feature.exists)
        app.tabBars.buttons["Reports"].tap()
        XCTAssertTrue(app.buttons["reports.monthlyReview"].waitForExistence(timeout: 10))
        XCTAssertFalse(ask.exists)

        app.tabBars.buttons["More"].tap()
        tapControl(toggle) { toggle.value as? String == "1" }
        XCTAssertTrue(provider.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Choose"].exists || (provider.value as? String) == "Choose" || provider.label.contains("Choose"),
                      "a provider was picked for the user")
        XCTAssertFalse(feature.exists, "features need a provider first")
        app.tabBars.buttons["Reports"].tap()
        XCTAssertTrue(ask.waitForExistence(timeout: 5))

        app.tabBars.buttons["More"].tap()
        tapControl(toggle) { toggle.value as? String == "0" }
        XCTAssertTrue(provider.waitForNonExistence(timeout: 5))
        app.tabBars.buttons["Reports"].tap()
        XCTAssertTrue(ask.waitForNonExistence(timeout: 5))
    }

    @MainActor
    func testSuggestedRuleOpensForAIReviewAndCanBeCancelled() {
        let app = XCUIApplication()
        app.launchArguments = [
            "-loadDemoData", "-seedRuleSuggestions", "-initialTab", "4", "-llm.enabled", "YES",
            "-llm.provider", "openAICompatible", "-llm.custom.baseURL", "https://example.invalid/v1",
            "-llm.model.openAICompatible", "test-model",
        ]
        app.launch()
        let rules = rowOnHub("Rules", in: app)
        XCTAssertTrue(rules.waitForExistence(timeout: 8))
        rules.tap()
        let suggestion = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'ruleSuggestion.'")).firstMatch
        XCTAssertTrue(suggestion.waitForExistence(timeout: 8))
        suggestion.tap()
        let review = app.buttons["ruleSuggestion.review"]
        XCTAssertTrue(review.waitForExistence(timeout: 5))
        review.tap()
        let confirm = app.alerts.firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.buttons["Cancel"].tap()
        XCTAssertTrue(confirm.waitForNonExistence(timeout: 5))
        app.buttons["Cancel"].firstMatch.tap()
        XCTAssertTrue(suggestion.waitForExistence(timeout: 5))
        suggestion.swipeLeft()
        let dismiss = app.buttons["ruleSuggestion.dismiss"].firstMatch
        XCTAssertTrue(dismiss.waitForExistence(timeout: 5))
        dismiss.tap()
        XCTAssertTrue(suggestion.waitForNonExistence(timeout: 5))
    }

    @MainActor
    func testEnglishRuleDraftOpensForReview() {
        let app = XCUIApplication()
        app.launchArguments = ["-loadDemoData", "-initialTab", "4"]
        app.launch()

        let rules = rowOnHub("Rules", in: app)
        XCTAssertTrue(rules.waitForExistence(timeout: 5))
        rules.tap()
        let add = app.buttons["Add Rule"]
        XCTAssertTrue(add.waitForExistence(timeout: 5))
        add.tap()
        let expand = app.buttons["naturalDraft.expand"].firstMatch
        XCTAssertTrue(expand.waitForExistence(timeout: 5))
        expand.tap()
        let input = app.descendants(matching: .any)["naturalDraft.text"].firstMatch
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        input.tap()
        input.typeText("Categorize Whole Foods as Groceries except when notes contain work")
        app.buttons["naturalDraft.review"].tap()
        XCTAssertTrue(app.buttons["Save"].wait(for: \.isEnabled, toEqual: true, timeout: 5))
        XCTAssertTrue(expand.waitForNonExistence(timeout: 5))
    }

    @MainActor
    func testHubOpensEverySettingsDestination() {
        let app = XCUIApplication()
        app.launchArguments = ["-loadDemoData", "-initialTab", "4"]
        app.launch()

        XCTAssertFalse(app.buttons["Display Options"].exists,
                       "display options belong on the Budget tab")

        for destination in [
            "Connection & Data",
            "Transactions & Automation",
            "Display",
            "Notifications",
            "Privacy",
            "Scheduled Transactions",
            "Rules",
            "Bank Sync",
            "History",
            "Support & Diagnostic",
        ] {
            let row = rowOnHub(destination, in: app)
            XCTAssertTrue(row.waitForExistence(timeout: 5), "\(destination) row not found")
            row.tap()

            let navigationBar = app.navigationBars[
                destination == "Support & Diagnostic" ? "Support" : destination
            ]
            XCTAssertTrue(
                navigationBar.waitForExistence(timeout: 5),
                "\(destination) screen did not open"
            )
            assertExpectedContent(for: destination, in: app)
            navigationBar.buttons.element(boundBy: 0).tap()
            if destination == "Support & Diagnostic" {
                // Assert Privacy Policy and the App Version footer once back on
                // the hub, where the Information section is on screen.
                XCTAssertTrue(
                    app.descendants(matching: .any)["settings.privacyPolicy"].waitForExistence(timeout: 5),
                    "Privacy Policy row missing from the Information section"
                )
                let appVersion = app.staticTexts["settings.appVersion"]
                // The footer may still be below the fold on smaller devices.
                scrollUntilHittable(appVersion, in: app, maxSwipes: 8)
                XCTAssertTrue(
                    appVersion.waitForExistence(timeout: 5),
                    "App Version footer missing below the Information section"
                )
                XCTAssertTrue(appVersion.label.hasPrefix("Actuali • App Version "))
                XCTAssertTrue(appVersion.label.hasSuffix(")"))
            }
        }
    }

    /// The Shortcuts section (GH #528) pushes the bottom rows below the
    /// fold, and a SwiftUI Form doesn't materialize off-screen rows — swipe
    /// until the row exists before asserting on it.
    @MainActor
    private func rowOnHub(_ title: String, in app: XCUIApplication) -> XCUIElement {
        let button = app.buttons.matching(
            NSPredicate(format: "label == %@", title)
        ).firstMatch
        let link = app.links.matching(
            NSPredicate(format: "label == %@", title)
        ).firstMatch
        var swipes = 0
        while !button.exists && !link.exists && swipes < 8 {
            app.swipeUp()
            swipes += 1
        }
        return button.exists ? button : link
    }

    /// Scroll Transactions & Automation down to its Experimental section.
    @MainActor
    private func experimentalToggles(in app: XCUIApplication) -> (
        goalTemplates: XCUIElement,
        automationsEditor: XCUIElement
    ) {
        let goalTemplates = app.descendants(matching: .any)["transactionAutomation.goalTemplates"]
        let automationsEditor = app.descendants(matching: .any)["transactionAutomation.automationsEditor"]
        // The toggles moved to Preferences → Notifications; a Form only
        // materializes on-screen rows, so check on every page scrolled past.
        let assertNoNotificationToggles = {
            for toggle in ["New Transaction Alerts", "Credit Card Due Reminders"] {
                XCTAssertFalse(app.switches[toggle].exists,
                               "\(toggle) appeared in Transactions & Automation")
            }
        }
        var swipes = 0
        while !goalTemplates.exists || !automationsEditor.exists, swipes < 30 {
            assertNoNotificationToggles()
            app.swipeUp(velocity: .slow)
            swipes += 1
        }
        XCTAssertTrue(goalTemplates.waitForExistence(timeout: 5),
                      "Budget Goal Templates should live in Transactions & Automation")
        XCTAssertTrue(automationsEditor.waitForExistence(timeout: 5),
                      "Automations Editor should live in Transactions & Automation")
        assertNoNotificationToggles()
        return (goalTemplates, automationsEditor)
    }

    @MainActor
    func testShortcutTransactionConfirmationTogglePersistsAcrossLaunches() {
        let app = XCUIApplication()
        let demoLaunchArguments = ["-loadDemoData", "-initialTab", "4"]
        app.launchArguments = demoLaunchArguments + [
            "-resetShortcutTransactionConfirmationForUITest",
        ]
        app.launch()

        let settingsRow = rowOnHub("Notifications", in: app)
        XCTAssertTrue(settingsRow.waitForExistence(timeout: 5))
        settingsRow.tap()

        XCTAssertTrue(app.navigationBars["Notifications"].waitForExistence(timeout: 5))
        let toggle = app.switches["notifications.shortcutTransactionConfirmation"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        XCTAssertEqual(toggle.value as? String, "1", "The test fixture should start enabled")

        // Only turn the setting off. Enabling it would open the system
        // notification-permission prompt and make the test tap nondeterministic.
        // Some SwiftUI Form toggles expose a container switch around the
        // actual control. Use the same inner-switch-aware helper as the
        // other notification settings UI tests.
        tapControl(toggle) { toggle.value as? String == "0" }
        XCTAssertEqual(toggle.value as? String, "0")

        app.terminate()
        app.launchArguments = demoLaunchArguments
        app.launch()

        let reopenedSettingsRow = rowOnHub("Notifications", in: app)
        XCTAssertTrue(reopenedSettingsRow.waitForExistence(timeout: 5))
        reopenedSettingsRow.tap()

        XCTAssertTrue(app.navigationBars["Notifications"].waitForExistence(timeout: 5))
        let reopenedToggle = app.switches["notifications.shortcutTransactionConfirmation"]
        XCTAssertTrue(reopenedToggle.waitForExistence(timeout: 5))
        XCTAssertEqual(reopenedToggle.value as? String, "0")
    }

    @MainActor
    func testAutomationsEditorToggleDependencyInSettings() {
        let disabledApp = XCUIApplication()
        disabledApp.launchArguments = ["-loadDemoData", "-initialTab", "4"]
        disabledApp.launch()

        let disabledRow = rowOnHub("Transactions & Automation", in: disabledApp)
        XCTAssertTrue(disabledRow.waitForExistence(timeout: 5))
        disabledRow.tap()
        let disabledToggles = experimentalToggles(in: disabledApp)
        XCTAssertEqual(disabledToggles.goalTemplates.value as? String, "0",
                       "Goal Templates should start disabled in the default demo budget")
        XCTAssertFalse(disabledToggles.automationsEditor.isEnabled,
                       "Automations Editor requires Goal Templates")
        disabledApp.terminate()

        let enabledApp = XCUIApplication()
        enabledApp.launchArguments = [
            "-loadDemoData", "-demoGoalTemplatesEnabled", "-initialTab", "4",
        ]
        enabledApp.launch()

        let enabledRow = rowOnHub("Transactions & Automation", in: enabledApp)
        XCTAssertTrue(enabledRow.waitForExistence(timeout: 5))
        enabledRow.tap()
        let enabledToggles = experimentalToggles(in: enabledApp)
        XCTAssertEqual(enabledToggles.goalTemplates.value as? String, "1",
                       "The fixture should load the synced Goal Templates preference")
        XCTAssertTrue(enabledToggles.automationsEditor.isEnabled,
                      "Automations Editor should be enabled when Goal Templates is enabled")
    }

    @MainActor
    func testShowBalanceImpactLivesInTransactionsAndAutomation() {
        let app = XCUIApplication()
        app.launchArguments = ["-loadDemoData", "-initialTab", "4", "-showTransactionImpactCue", "YES"]
        app.launch()

        let row = rowOnHub("Transactions & Automation", in: app)
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.tap()
        let toggle = app.switches["transactionAutomation.showBalanceImpact"]
        for _ in 0..<8 where !toggle.exists {
            app.swipeUp(velocity: .slow)
        }
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        XCTAssertEqual(toggle.value as? String, "1", "launch argument seeds Show Balance Impact on")
        tapControl(toggle) { toggle.value as? String == "0" }
    }

    @MainActor
    func testSupportShowsDiagnosticReportWithCopyAndShare() {
        let app = XCUIApplication()
        app.launchArguments = ["-loadDemoData", "-initialTab", "4"]
        app.launch()

        let support = rowOnHub("Support & Diagnostic", in: app)
        XCTAssertTrue(support.waitForExistence(timeout: 5))
        support.tap()

        let diagnosticReport = app.buttons["support.diagnosticReport"]
        XCTAssertTrue(diagnosticReport.waitForExistence(timeout: 5))
        diagnosticReport.tap()

        XCTAssertTrue(app.navigationBars["Diagnostic Report"].waitForExistence(timeout: 5))

        let copyButton = app.buttons["diagnosticReport.copy"]
        XCTAssertTrue(copyButton.waitForExistence(timeout: 5))
        copyButton.tap()
        XCTAssertEqual(copyButton.label, "Diagnostic Report Copied")

        XCTAssertTrue(app.buttons["diagnosticReport.share"].waitForExistence(timeout: 5))
        let report = app.staticTexts["diagnosticReport.text"]
        XCTAssertTrue(report.waitForExistence(timeout: 5))
        let capturedText = report.label
        // The generated timestamp used to change each second, replacing the
        // selectable text and making the copied/shared report drift.
        Thread.sleep(forTimeInterval: 2)
        XCTAssertEqual(report.label, capturedText)
    }

    @MainActor
    func testBudgetSelectionPickerShowsOtherBudgetsAndDismissesOnSelection() {
        let app = XCUIApplication()
        app.launchArguments = [
            "-loadDemoData",
            "-connectedServerSettings",
            "-budgetSelectionFixture",
            "-initialTab",
            "4",
        ]
        app.launch()

        let row = app.buttons["Connection & Data"]
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.tap()

        let selected = app.buttons["budget-selection-selected"]
        XCTAssertTrue(selected.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Other Budget"].exists)
        XCTAssertFalse(app.buttons["Encrypted Budget"].exists)

        selected.tap()

        let other = app.buttons["Other Budget"]
        XCTAssertTrue(other.waitForExistence(timeout: 5))

        let encrypted = app.buttons["Encrypted Budget"]
        XCTAssertTrue(encrypted.waitForExistence(timeout: 5))
        XCTAssertTrue(encrypted.images.firstMatch.waitForExistence(timeout: 5))

        other.tap()

        XCTAssertFalse(app.buttons["Other Budget"].waitForExistence(timeout: 2))
        XCTAssertFalse(app.buttons["Encrypted Budget"].waitForExistence(timeout: 2))
        XCTAssertTrue(app.buttons["budget-selection-selected"].exists)
    }

    /// An encrypted budget with no key on this device (never unlocked, or its
    /// key was dropped after the password changed) asks for the password.
    @MainActor
    func testBudgetSelectionPickerAsksForPasswordOfEncryptedBudget() {
        let app = XCUIApplication()
        app.launchArguments = [
            "-loadDemoData",
            "-connectedServerSettings",
            "-budgetSelectionFixture",
            "-initialTab",
            "4",
        ]
        app.launch()

        let row = app.buttons["Connection & Data"]
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.tap()

        let selected = app.buttons["budget-selection-selected"]
        XCTAssertTrue(selected.waitForExistence(timeout: 5))
        selected.tap()

        let encrypted = app.buttons["Encrypted Budget"]
        XCTAssertTrue(encrypted.waitForExistence(timeout: 5))
        encrypted.tap()

        XCTAssertTrue(app.navigationBars["Unlock Budget"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.secureTextFields["Encryption password"].exists)
    }

    @MainActor
    func testBudgetSelectionLongPressShowsManagementActions() {
        let app = XCUIApplication()
        app.launchArguments = [
            "-loadDemoData",
            "-connectedServerSettings",
            "-budgetSelectionFixture",
            "-initialTab",
            "4",
        ]
        app.launch()

        let row = app.buttons["Connection & Data"]
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.tap()

        let selected = app.buttons["budget-selection-selected"]
        XCTAssertTrue(selected.waitForExistence(timeout: 5))
        selected.press(forDuration: 1.0)

        XCTAssertTrue(app.buttons["Remove from This Device"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Delete from Server…"].waitForExistence(timeout: 5))
    }
}
