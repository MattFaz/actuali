import SwiftUI
import UIKit
import UserNotifications

struct NotificationsSettingsView: View {
    @EnvironmentObject private var budgetStore: BudgetStore
    @State private var transactionNotificationsEnabled = TransactionNotificationSettings().isEnabled
    @State private var offBudgetNotificationsIncluded = TransactionNotificationSettings().includesOffBudget
    @State private var creditCardDueNotificationsEnabled = CreditCardNotificationSettings().isEnabled
    @AppStorage(TransactionLogNotificationSettings.key) private var shortcutTransactionConfirmationEnabled = true
    @AppStorage(AppIconBadge.key) private var appIconBadgeEnabled = false
    @State private var notificationPermissionDenied = false
    @State private var badgePermissionDenied = false

    /// Persists the opt-in and requests permission on enable. Background
    /// refresh runs regardless of this toggle (it keeps data fresh for
    /// everyone); only notification posting is gated on it.
    private var transactionNotificationsBinding: Binding<Bool> {
        Binding(
            get: { transactionNotificationsEnabled },
            set: { enabled in
                transactionNotificationsEnabled = enabled
                TransactionNotificationSettings().isEnabled = enabled
                if enabled {
                    Task { await enableTransactionNotifications() }
                } else {
                    Task { await refreshNotificationPermissionState() }
                }
            }
        )
    }

    private var creditCardDueRemindersBinding: Binding<Bool> {
        Binding(
            get: { creditCardDueNotificationsEnabled },
            set: { enabled in
                creditCardDueNotificationsEnabled = enabled
                CreditCardNotificationSettings().isEnabled = enabled
                Task {
                    if enabled {
                        await enableTransactionNotifications()
                    }
                    await budgetStore.scheduleCreditCardDueNotifications()
                }
            }
        )
    }

    var body: some View {
        Form {
            Section {
                Toggle(String(localized: "New Transaction Alerts"), isOn: transactionNotificationsBinding)
                    .accessibilityIdentifier("notifications.newTransactionAlerts")
                if transactionNotificationsEnabled {
                    Toggle(String(localized: "Include Off-Budget Accounts"), isOn: $offBudgetNotificationsIncluded)
                        .accessibilityIdentifier("notifications.includeOffBudget")
                        .onChange(of: offBudgetNotificationsIncluded) { _, included in
                            TransactionNotificationSettings().includesOffBudget = included
                        }
                }
                Toggle(String(localized: "Credit Card Due Reminders"), isOn: creditCardDueRemindersBinding)
                    .accessibilityIdentifier("notifications.creditCardDueReminders")

                if notificationPermissionDenied {
                    Button(String(localized: "Open Settings to Allow Notifications")) {
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            UIApplication.shared.open(url)
                        }
                    }
                    .accessibilityIdentifier("notifications.openSettings")
                }
            } footer: {
                if notificationPermissionDenied {
                    Text(String(localized: "Notifications are turned off for Actuali in the Settings app, so alerts can't be delivered."))
                } else {
                    Text(String(localized: "New transaction alerts require Background App Refresh. Credit card due reminders are sent 7, 5, 3, and 1 days before payment is due for cards with an unpaid balance."))
                }
            }
            Section {
                Toggle(String(localized: "Shortcut Transaction Confirmation"), isOn: $shortcutTransactionConfirmationEnabled)
                    .accessibilityIdentifier("notifications.shortcutTransactionConfirmation")
                    .onChange(of: shortcutTransactionConfirmationEnabled) { _, enabled in
                        Task {
                            if enabled {
                                await enableTransactionNotifications()
                            } else {
                                await refreshNotificationPermissionState()
                            }
                        }
                    }
            } footer: {
                Text(String(localized: "Show a notification after an iOS Shortcut logs a transaction."))
            }
            Section {
                Toggle(String(localized: "App Icon Badge"), isOn: $appIconBadgeEnabled)
                    .accessibilityIdentifier("notifications.appIconBadge")
                    .onChange(of: appIconBadgeEnabled) { _, enabled in
                        Task {
                            if enabled {
                                await enableTransactionNotifications()
                                await AppIconBadge.set(budgetStore.uncategorizedCount)
                            } else {
                                await AppIconBadge.set(0)
                            }
                            await refreshNotificationPermissionState()
                        }
                    }
                if badgePermissionDenied {
                    Button(String(localized: "Open Settings to Allow Notifications")) {
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            UIApplication.shared.open(url)
                        }
                    }
                    .accessibilityIdentifier("notifications.openBadgeSettings")
                }
            } footer: {
                if badgePermissionDenied {
                    Text(String(localized: "Badges are turned off for Actuali in the Settings app, so the count can't be shown."))
                } else {
                    Text(String(localized: "Show the number of uncategorized transactions on the app icon."))
                }
            }
        }
        .readableWidth()
        .navigationTitle(String(localized: "Notifications"))
        .navigationBarTitleDisplayMode(.inline)
        .task { await refreshNotificationPermissionState() }
    }

    private func enableTransactionNotifications() async {
        let center = UNUserNotificationCenter.current()
        let granted = await (try? center.requestAuthorization(options: [.alert, .sound, .badge])) ?? false
        notificationPermissionDenied = !granted
    }

    /// Permission can change in the Settings app while we're backgrounded;
    /// re-check whenever the screen appears.
    private func refreshNotificationPermissionState() async {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        let alertsWanted = transactionNotificationsEnabled
            || creditCardDueNotificationsEnabled
            || shortcutTransactionConfirmationEnabled
        notificationPermissionDenied = alertsWanted && settings.authorizationStatus == .denied
        // Also catches permission granted before `.badge` was requested: iOS
        // never re-prompts, so the user has to flip Badges on in Settings.
        badgePermissionDenied = appIconBadgeEnabled && settings.badgeSetting == .disabled
    }
}
