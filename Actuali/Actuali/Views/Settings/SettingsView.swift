import SwiftUI

private let privacyPolicyURL = URL(string: "https://actuali.mfazz.com/privacy")!

struct SettingsItem {
    let title: String
    let systemImage: String
    let destination: () -> AnyView
    var identifier: String?
}

/// Like `SettingsItem`, but for rows that open an external URL instead of
/// navigating within the app.
struct SettingsLinkItem {
    let title: String
    let systemImage: String
    let url: URL
}

/// Label for `Link` and `Button` rows: icon keeps the accent tint, text stays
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
    @Environment(\.locale) private var locale

    static var preferencesItems: [SettingsItem] {
        [
            SettingsItem(title: String(localized: "AI Assistant"), systemImage: "sparkles", destination: { AnyView(AIAssistantSettingsView()) }),
            SettingsItem(title: String(localized: "Display"), systemImage: "iphone", destination: { AnyView(DisplaySettingsView()) }),
            SettingsItem(title: String(localized: "Notifications"), systemImage: "bell", destination: { AnyView(NotificationsSettingsView()) }),
            SettingsItem(title: String(localized: "Privacy"), systemImage: "hand.raised", destination: { AnyView(PrivacySettingsView()) }),
            SettingsItem(title: String(localized: "Transactions & Automation"), systemImage: "arrow.left.arrow.right", destination: { AnyView(TransactionAutomationSettingsView()) }),
        ].sorted { Self.titlePrecedes($0.title, $1.title) }
    }

    static func manageItems(budgetId: String?) -> [SettingsItem] {
        var items = [
            SettingsItem(title: String(localized: "Bank Sync"), systemImage: "building.columns", destination: { AnyView(BankSyncSetupView()) }),
            SettingsItem(title: String(localized: "Bills & Calendar"), systemImage: "calendar", destination: { AnyView(BillsCalendarView()) }),
            SettingsItem(title: String(localized: "History"), systemImage: "clock.arrow.circlepath", destination: { AnyView(HistoryView()) }),
            SettingsItem(title: String(localized: "Scheduled Transactions"), systemImage: "calendar.badge.clock", destination: { AnyView(SchedulesListView()) }),
            SettingsItem(title: String(localized: "Tags"), systemImage: "number", destination: { AnyView(TagsListView()) }),
        ]
        if let budgetId {
            items.append(SettingsItem(title: String(localized: "Smart Inbox"), systemImage: "tray", destination: {
                AnyView(SmartInboxView(budgetId: budgetId).id(budgetId))
            }, identifier: "settings.smartInbox"))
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

    /// Pages with no row under Manage to reach them by when they aren't in the tab bar.
    private var pagesOutsideTabBar: [AppTab] {
        AppTab.defaultBar.filter { !budgetStore.tabBar.contains($0) }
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
                if !pagesOutsideTabBar.isEmpty {
                    Section(String(localized: "Pages")) {
                        // Opened as tabs, not pushed: each has a navigation stack of its own.
                        ForEach(pagesOutsideTabBar) { page in
                            Button {
                                NotificationRouter.shared.pendingTabNavigation = page.tabTag
                            } label: {
                                LinkRowLabel(title: page.label(locale: locale), systemImage: page.systemImage)
                            }
                            .accessibilityIdentifier("settings.page.\(page.rawValue)")
                        }
                    }
                }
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
                    ForEach(Self.manageItems(budgetId: budgetStore.currentBudgetId), id: \.title) { item in
                        NavigationLink {
                            item.destination()
                        } label: {
                            Label(item.title, systemImage: item.systemImage)
                        }
                        .accessibilityIdentifier(item.identifier ?? item.title)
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
