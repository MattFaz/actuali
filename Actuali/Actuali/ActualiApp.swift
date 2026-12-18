//
//  ActualiApp.swift
//  Actuali
//
//  Created by Matt Farrell on 9/12/2025.
//

import SwiftUI
import UserNotifications

@main
struct ActualiApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var budgetStore = BudgetStore.shared
    private let historyObserver: HistoryObserver
    @Environment(\.scenePhase) private var scenePhase

    init() {
        // BGTaskScheduler requires all handlers registered before launch ends.
        // (The notification delegate is set in AppDelegate.)
        BackgroundRefresh.register()
        historyObserver = HistoryObserver(store: BudgetStore.shared)
        #if DEBUG
        // Clean slate so BackgroundRefreshRowUITests always starts at "Never"
        // regardless of what earlier runs left in UserDefaults.
        if CommandLine.arguments.contains("-stampBackgroundRefreshOnBackground") {
            let status = BackgroundRefreshStatus()
            status.lastRun = nil
            status.lastScheduleAttempt = nil
            status.lastScheduleError = nil
        }
        // Start the shortcut-confirmation persistence UI test from a known
        // enabled state without toggling on (which would prompt iOS for
        // notification permission during the test).
        if CommandLine.arguments.contains("-resetShortcutTransactionConfirmationForUITest") {
            TransactionLogNotificationSettings().showsSuccessNotification = true
        }
        #endif
    }

    var body: some Scene {
        WindowGroup {
            Group {
                #if DEBUG
                if CommandLine.arguments.contains("-showRuleConditionFixture") {
                    RuleConditionUITestFixture()
                } else if CommandLine.arguments.contains("-showScheduleRowFixture") {
                    ScheduleRowUITestFixture(upcoming: CommandLine.arguments.contains("-showUpcomingScheduleFixture"))
                } else {
                    ContentView()
                }
                #else
                ContentView()
                #endif
            }
            .environmentObject(budgetStore)
            .preferredColorScheme(budgetStore.appearanceMode.colorScheme)
            .tint(budgetStore.accent?.color)
            .sideMarginRoot()
            .task {
                #if DEBUG
                if CommandLine.arguments.contains("-loadDemoData") {
                    await budgetStore.loadDemoData(
                        tracking: CommandLine.arguments.contains("-loadTrackingDemoData"),
                        seedUncategorized: CommandLine.arguments.contains("-seedUncategorized"),
                        seedUnsupportedBankSync: CommandLine.arguments.contains("-seedUnsupportedBankSync"),
                        goalTemplatesEnabled: CommandLine.arguments.contains("-demoGoalTemplatesEnabled")
                    )
                }
                if CommandLine.arguments.contains("-resetStatusFilterState") {
                    // UI tests share the simulator's persisted defaults
                    // across launches, so a stale strip toggle or chip
                    // selection from any earlier session would poison
                    // the run. Force the known starting state instead.
                    budgetStore.transactionStatusFilter = .all
                    budgetStore.showTransactionStatusFilters = true
                }
                // A launch argument can only blank the id, not remove it, so a
                // blank one stands for "no budget open".
                if budgetStore.currentBudgetId?.isEmpty == true {
                    budgetStore.currentBudgetId = nil
                }
                if CommandLine.arguments.contains("-connectedServerSettings") {
                    // Seed the view state directly: fetchRemoteBudgets owns
                    // the single test seam that suppresses network work.
                    budgetStore.serverURL = "https://primary.example.com"
                    budgetStore.fallbackServerURL = ""
                    budgetStore.isConnected = true
                }
                if CommandLine.arguments.contains("-budgetSelectionFixture") {
                    var fixtureBudgets = [
                        BudgetStore.RemoteBudget(
                            id: "debug-other-budget",
                            name: "Other Budget",
                            groupId: nil,
                            isEncrypted: false
                        ),
                        BudgetStore.RemoteBudget(
                            id: "debug-encrypted-budget",
                            name: "Encrypted Budget",
                            groupId: nil,
                            isEncrypted: true
                        ),
                    ]
                    if let budgetId = budgetStore.currentBudgetId,
                       let local = BudgetFileManager.shared.listLocalBudgets().first(where: { $0.id == budgetId }) {
                        // The demo budget is local-only, so stamp a cloud file id on first.
                        // Without one, no row reads as selected and the picker never appears.
                        let cloudFileId = local.cloudFileId ?? "debug-current-budget"
                        if local.cloudFileId == nil {
                            let stamped = BudgetMetadata(
                                id: local.id,
                                budgetName: local.budgetName,
                                cloudFileId: cloudFileId,
                                groupId: local.groupId,
                                resetClock: local.resetClock,
                                lastUploaded: local.lastUploaded,
                                encryptKeyId: local.encryptKeyId
                            )
                            try? JSONEncoder().encode(stamped)
                                .write(to: BudgetFileManager.shared.metadataPath(for: local.id))
                            budgetStore.refreshCurrentLocalBudget()
                        }
                        fixtureBudgets.insert(
                            BudgetStore.RemoteBudget(
                                id: cloudFileId,
                                name: local.budgetName ?? "Current Budget",
                                groupId: local.groupId,
                                isEncrypted: local.encryptKeyId != nil
                            ),
                            at: 0
                        )
                    }
                    // With no budget open, the server list alone fills
                    // onboarding's Choose a Budget.
                    budgetStore.remoteBudgets = fixtureBudgets
                }

                // Stands in for coordinates the Add Transaction form would
                // have recorded, so PayeeLocationsUITests can clear them.
                if CommandLine.arguments.contains("-seedPayeeLocations") {
                    await budgetStore.seedDebugPayeeLocations(payeeName: "Whole Foods")
                }
                // Posts the same failure notification LogTransactionIntent
                // posts, so the notification-tap flow can be exercised
                // end-to-end by ActualiUITests.
                if CommandLine.arguments.contains("-postFailureNotification") {
                    try? await Task.sleep(for: .seconds(2))
                    // Clear leftovers from a previous UI-test run so the
                    // test taps our banner, not a stale one.
                    UNUserNotificationCenter.current().removeAllDeliveredNotifications()
                    await TransactionLogNotifier.notifyFailure(
                        message: "Repro: couldn't log transaction.",
                        payee: "Debug Payee",
                        amountCents: 1234,
                        currencyCode: budgetStore.currencyCode,
                        narrowSymbol: budgetStore.useNarrowCurrencySymbol,
                        prefill: TransactionPrefill(
                            accountId: nil,
                            payee: "Debug Payee",
                            amountCents: 1234,
                            date: Date()
                        )
                    )
                }
                // Same idea for the success path: posts the real success
                // notification so ActualiUITests can tap it and assert
                // the All Accounts navigation.
                if CommandLine.arguments.contains("-postSuccessNotification") {
                    try? await Task.sleep(for: .seconds(2))
                    UNUserNotificationCenter.current().removeAllDeliveredNotifications()
                    await TransactionLogNotifier.notifySuccess(
                        payee: "Debug Payee",
                        amountCents: 1234,
                        currencyCode: "USD"
                    )
                }
                #endif
            }
            .onChange(of: scenePhase) { oldPhase, newPhase in
                if newPhase == .active, oldPhase != .active {
                    // Submitting here as well as on backgrounding covers a
                    // first launch that never backgrounds cleanly and
                    // retries a submit that failed last time; a duplicate
                    // submit just replaces the pending request.
                    BackgroundRefresh.schedule()
                    Task {
                        await budgetStore.syncOnForeground()
                    }
                }
                if newPhase == .background {
                    BackgroundRefresh.schedule()
                    budgetStore.backupOnBackground()
                    #if DEBUG
                    // Stands in for a real background-refresh fire, which
                    // can't be triggered from a UI test: writes the same
                    // timestamp handle() writes, while Settings is not
                    // active — exactly the state the Settings row must
                    // recover from on reactivation.
                    if CommandLine.arguments.contains("-stampBackgroundRefreshOnBackground") {
                        BackgroundRefreshStatus().lastRun = Date()
                    }
                    #endif
                }
            }
            .overlay(alignment: .top) {
                if let notice = budgetStore.schedulePostNotice {
                    ToastView(text: notice)
                        .allowsHitTesting(false)
                }
            }
            .animation(AppAnimation.appearance, value: budgetStore.schedulePostNotice)
            .overlay(alignment: .bottom) {
                if !budgetStore.transactionImpactCues.isEmpty {
                    // Floats above the tab bar.
                    TransactionImpactPopup()
                        .environmentObject(budgetStore)
                        .padding(.bottom, 96)
                }
            }
            .animation(AppAnimation.appearance, value: budgetStore.transactionImpactCues)
        }
    }
}
