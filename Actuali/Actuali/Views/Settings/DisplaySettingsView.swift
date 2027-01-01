import SwiftUI

struct DisplaySettingsLoadRequest: Equatable {
    let budgetID: String?
    let databaseID: ObjectIdentifier?
}

struct DisplaySettingsView: View {
    @EnvironmentObject private var budgetStore: BudgetStore
    @Environment(\.locale) private var locale
    @ObservedObject private var accountIconStore = AccountIconCustomizationStore.shared
    @State private var dashboardPages: [DashboardPage] = []
    @AppStorage(SideMargin.storageKey) private var sideMargin = SideMargin.standard

    private var showAccountTypeIcons: Binding<Bool> {
        Binding(
            get: { accountIconStore.iconsEnabled(for: budgetStore.currentBudgetId) },
            set: { accountIconStore.setIconsEnabled($0, for: budgetStore.currentBudgetId) }
        )
    }

    /// Routes the picker's selection through `setCurrencyCode`, which
    /// persists the choice into the budget's own `preferences` table (not
    /// just UserDefaults) so it survives a relaunch (GH #59).
    private var currencySelection: Binding<String> {
        Binding(
            get: { budgetStore.currencyCode },
            set: { newValue in
                Task { await budgetStore.setCurrencyCode(newValue) }
            }
        )
    }

    private var numberFormatSelection: Binding<ActualNumberFormat> {
        Binding(
            get: { budgetStore.numberFormat },
            set: { newValue in
                Task { await budgetStore.setNumberFormat(newValue) }
            }
        )
    }

    /// A start page taken out of the tab bar stays stored, so it is back when its tab is.
    private var startPageSelection: Binding<AppTab> {
        Binding(
            get: { budgetStore.startTab.start(in: budgetStore.tabBar) },
            set: { budgetStore.startTab = $0 }
        )
    }

    private var currentLoadRequest: DisplaySettingsLoadRequest {
        DisplaySettingsLoadRequest(
            budgetID: budgetStore.currentBudgetId,
            databaseID: budgetStore.databaseForLogger.map(ObjectIdentifier.init)
        )
    }

    var body: some View {
        Form {
            Section {
                Picker("Currency", selection: currencySelection) {
                    // Empty code = no currency, matching Actual's
                    // defaultCurrencyCode convention. Amounts render as
                    // plain numbers.
                    Text("None").tag("")
                    ForEach(currencyOptions) { option in
                        Text("\(option.symbol) \(option.code)").tag(option.code)
                    }
                }

                Picker("Number Formatting", selection: numberFormatSelection) {
                    ForEach(ActualNumberFormat.allCases) { format in
                        Text(format.example).tag(format)
                    }
                }

                // Meaningless with no currency selected, so hidden there.
                if !budgetStore.currencyCode.isEmpty {
                    Toggle("Symbol Only", isOn: $budgetStore.useNarrowCurrencySymbol)
                }

                Toggle(String(localized: "Hide Decimal Places"), isOn: $budgetStore.hideDecimalPlaces)
                    .accessibilityIdentifier("displaySettings.hideDecimalPlaces")
            } header: {
                Text("Amount Formatting")
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    if !budgetStore.currencyCode.isEmpty {
                        Text("Symbol Only shows amounts with just the currency symbol — $ instead of NZ$.")
                    }
                    Text(String(localized: "Hide Decimal Places rounds displayed amounts to whole units without changing their values."))
                }
            }

            Section("Appearance") {
                Picker("Appearance", selection: $budgetStore.appearanceMode) {
                    ForEach(AppearanceMode.allCases) { mode in
                        Text(mode.label(locale: locale)).tag(mode)
                    }
                }

                AccentColorPicker(selection: $budgetStore.accent)

                Toggle("Show Account Icons", isOn: showAccountTypeIcons)

                // This list moves as the slider does, which is the preview.
                VStack(alignment: .leading) {
                    Text("Side Margins")
                        .accessibilityHidden(true)
                    Slider(value: $sideMargin, in: SideMargin.range, step: 2) {
                        Text("Side Margins")
                    }
                    .accessibilityValue(Text(sideMargin, format: .number))
                    .accessibilityIdentifier("displaySettings.sideMargin")
                }
            }

            if budgetStore.currentBudgetId != nil {
                Section {
                    NavigationLink("Report Month Start") {
                        MonthStartSettingsView()
                    }
                    .accessibilityIdentifier("displaySettings.monthStart")
                }
            }

            Section {
                NavigationLink("Tab Bar") {
                    TabBarSettingsView()
                }
                .accessibilityIdentifier("displaySettings.tabBar")

                Picker("Start Page", selection: startPageSelection) {
                    ForEach(budgetStore.tabBar) { tab in
                        Text(tab.label(locale: locale)).tag(tab)
                    }
                }

                // Nothing to choose between with one page, and the picker
                // would only ever offer the page already on screen.
                if dashboardPages.count > 1 {
                    Picker("Default Dashboard", selection: $budgetStore.defaultDashboardPageId) {
                        Text("First Dashboard").tag(nil as String?)
                        ForEach(dashboardPages) { page in
                            Text(page.name.isEmpty ? "Untitled" : page.name)
                                .tag(page.id as String?)
                        }
                    }
                }
            } header: {
                Text("App Navigation")
            } footer: {
                Text("Start Page takes effect the next time the app opens.")
            }
        }
        .readableWidth()
        .navigationTitle("Display")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: currentLoadRequest) { [request = currentLoadRequest] in
            await reloadDashboardPages(request: request)
        }
    }

    nonisolated static func shouldPublish(
        request: DisplaySettingsLoadRequest,
        currentRequest: DisplaySettingsLoadRequest,
        taskIsCancelled: Bool
    ) -> Bool {
        !taskIsCancelled && request == currentRequest
    }

    private func reloadDashboardPages(request: DisplaySettingsLoadRequest) async {
        guard let database = budgetStore.databaseForLogger else {
            guard Self.shouldPublish(
                request: request,
                currentRequest: currentLoadRequest,
                taskIsCancelled: Task.isCancelled
            ) else { return }
            dashboardPages = []
            return
        }
        // Bail on a failed or cancelled read rather than treating "no pages"
        // as fact: a budget switch cancels this task mid-read and resumes
        // after currentBudgetId has already flipped, so clearing the default
        // here would wipe the *incoming* budget's preference.
        guard let pages = try? await database.fetchDashboardPages(), Self.shouldPublish(
            request: request,
            currentRequest: currentLoadRequest,
            taskIsCancelled: Task.isCancelled
        ) else { return }
        dashboardPages = pages
        // A default naming a page that's since been deleted has no tag to
        // match in the picker, and the Reports tab already falls back to the
        // first page — so drop it rather than show a phantom selection.
        if let id = budgetStore.defaultDashboardPageId,
           !pages.contains(where: { $0.id == id }) {
            budgetStore.defaultDashboardPageId = nil
        }
    }
}
