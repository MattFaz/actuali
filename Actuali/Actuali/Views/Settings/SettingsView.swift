import SwiftUI

private let privacyPolicyURL = URL(string: "https://actuali.mfazz.com/privacy")!

struct SettingsItem {
    let title: String
    let systemImage: String
    let destination: () -> AnyView
}

/// Like `SettingsItem`, but for rows that open an external URL instead of
/// navigating within the app.
struct SettingsLinkItem {
    let title: String
    let systemImage: String
    let url: URL
}

/// Label for external `Link` rows: icon keeps the accent tint, text stays
/// primary so it matches the `NavigationLink` rows.
private struct LinkRowLabel: View {
    let title: String
    let systemImage: String

    var body: some View {
        Label {
            Text(title).foregroundStyle(Color.primary)
        } icon: {
            Image(systemName: systemImage).foregroundStyle(Color.accentColor)
        }
    }
}

struct SettingsView: View {
    @EnvironmentObject private var budgetStore: BudgetStore

    static var preferencesItems: [SettingsItem] {
        [
            SettingsItem(title: String(localized: "AI Assistant"), systemImage: "sparkles", destination: { AnyView(AIAssistantSettingsView()) }),
            SettingsItem(title: String(localized: "Display"), systemImage: "iphone", destination: { AnyView(DisplaySettingsView()) }),
            SettingsItem(title: String(localized: "Notifications"), systemImage: "bell", destination: { AnyView(NotificationsSettingsView()) }),
            SettingsItem(title: String(localized: "Privacy"), systemImage: "hand.raised", destination: { AnyView(PrivacySettingsView()) }),
            SettingsItem(title: String(localized: "Transactions & Automation"), systemImage: "arrow.left.arrow.right", destination: { AnyView(TransactionAutomationSettingsView()) }),
        ].sorted { Self.titlePrecedes($0.title, $1.title) }
    }

    static func manageItems(includeRules: Bool) -> [SettingsItem] {
        var items = [
            SettingsItem(title: String(localized: "Bank Sync"), systemImage: "building.columns", destination: { AnyView(BankSyncSetupView()) }),
            SettingsItem(title: String(localized: "Bills & Calendar"), systemImage: "calendar", destination: { AnyView(BillsCalendarView()) }),
            SettingsItem(title: String(localized: "History"), systemImage: "clock.arrow.circlepath", destination: { AnyView(HistoryView()) }),
            SettingsItem(title: String(localized: "Scheduled Transactions"), systemImage: "calendar.badge.clock", destination: { AnyView(SchedulesListView()) }),
            SettingsItem(title: String(localized: "Tags"), systemImage: "number", destination: { AnyView(TagsListView()) }),
        ]
        if includeRules {
            items.append(SettingsItem(title: String(localized: "Rules"), systemImage: "list.bullet.rectangle", destination: { AnyView(RulesListView()) }))
        }
        return items.sorted { Self.titlePrecedes($0.title, $1.title) }
    }

    /// Shared iCloud shortcuts offered for one-tap import on the More tab.
    static var shortcutItems: [SettingsLinkItem] {
        [
            SettingsLinkItem(
                title: String(localized: "Log Wallet Payments Automatically"),
                systemImage: "wallet.pass",
                url: URL(string: "https://www.icloud.com/shortcuts/48afadc0957a44fa9eaee51ca76ab0d6")!
            ),
        ].sorted { Self.titlePrecedes($0.title, $1.title) }
    }

    static var informationItems: [SettingsItem] {
        [
            SettingsItem(
                title: String(localized: "Support & Diagnostic"),
                systemImage: "questionmark.circle",
                destination: { AnyView(SupportView()) }
            ),
        ].sorted { Self.titlePrecedes($0.title, $1.title) }
    }

    /// External links offered in the Information section of the More tab.
    nonisolated static var informationLinkItems: [SettingsLinkItem] {
        [
            SettingsLinkItem(
                title: String(localized: "Privacy Policy"),
                systemImage: "lock.shield",
                url: privacyPolicyURL
            ),
        ]
    }

    nonisolated static func titlePrecedes(_ lhs: String, _ rhs: String) -> Bool {
        lhs.localizedCaseInsensitiveCompare(rhs) == .orderedAscending
    }

    private var appVersion: String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String
            ?? "Unknown"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String
            ?? "Unknown"
        return "\(version) (\(build))"
    }

    var body: some View {
        NavigationStack {
            Form {
                Section(String(localized: "Data")) {
                    NavigationLink {
                        ConnectionDataSettingsView()
                    } label: {
                        Label(String(localized: "Connection & Data"), systemImage: "server.rack")
                    }
                }
                Section(String(localized: "Preferences")) {
                    ForEach(Self.preferencesItems, id: \.title) { item in
                        NavigationLink {
                            item.destination()
                        } label: {
                            Label(item.title, systemImage: item.systemImage)
                        }
                    }
                }
                Section(String(localized: "Manage")) {
                    if let budgetId = budgetStore.currentBudgetId {
                        NavigationLink {
                            SmartInboxView(budgetId: budgetId)
                                .id(budgetId)
                        } label: {
                            Label("Smart Inbox", systemImage: "tray")
                        }
                        .accessibilityIdentifier("settings.smartInbox")
                    }
                    ForEach(Self.manageItems(includeRules: budgetStore.currentBudgetId != nil), id: \.title) { item in
                        NavigationLink {
                            item.destination()
                        } label: {
                            Label(item.title, systemImage: item.systemImage)
                        }
                    }
                }
                Section {
                    ForEach(Self.shortcutItems, id: \.title) { item in
                        Link(destination: item.url) {
                            LinkRowLabel(title: item.title, systemImage: item.systemImage)
                        }
                    }
                } header: {
                    Text(String(localized: "iOS Shortcuts"))
                } footer: {
                    Text(String(localized: "Before using a shortcut, set up Card & Account Mappings in More → Transactions & Automation so purchases route to the right account."))
                }
                Section {
                    ForEach(Self.informationLinkItems, id: \.title) { item in
                        Link(destination: item.url) {
                            LinkRowLabel(title: item.title, systemImage: item.systemImage)
                        }
                        .accessibilityIdentifier("settings.privacyPolicy")
                    }
                    ForEach(Self.informationItems, id: \.title) { item in
                        NavigationLink {
                            item.destination()
                        } label: {
                            Label(item.title, systemImage: item.systemImage)
                        }
                    }
                } header: {
                    Text(String(localized: "Information"))
                } footer: {
                    Text(String(localized: "Actuali • App Version \(appVersion)"))
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity)
                        .accessibilityIdentifier("settings.appVersion")
                }
            }
            .readableWidth()
            // This hub's root is a Form, and a Form's rows would otherwise run
            // under iPhone Duo's side bar. The Add tab applies the same modifier
            // at its call site, because that Form also opens as a sheet.
            .clearOfSideBar()
            .toolbar(.hidden, for: .navigationBar)
        }
        // Keep the store-wide loading indicator above the navigation stack so
        // operations started from any destination remain covered, not only
        // work launched from the hub form.
        .overlay {
            if budgetStore.isLoading {
                ProgressView()
            }
        }
    }
}

#Preview {
    SettingsView()
        .environmentObject(BudgetStore.previewInstance())
}
