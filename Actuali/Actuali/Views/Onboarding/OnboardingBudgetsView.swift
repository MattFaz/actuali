import SwiftUI

/// The server's budgets, once signed in with none open. Picking one downloads
/// it, and the app moves on to the tabs as soon as it is the current budget.
struct OnboardingBudgetsView: View {
    @EnvironmentObject private var budgetStore: BudgetStore
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var budgetToUnlock: BudgetStore.RemoteBudget?
    @State private var showingDisconnect = false

    private var serverHost: String {
        URL(string: budgetStore.serverURL)?.host() ?? budgetStore.serverURL
    }

    var body: some View {
        List {
            if budgetStore.remoteBudgets.isEmpty {
                Section {
                    if budgetStore.isLoading {
                        ProgressView()
                            .frame(maxWidth: .infinity)
                    } else {
                        emptyState
                    }
                }
                .listRowBackground(Color.clear)
            } else {
                Section {
                    ForEach(budgetStore.remoteBudgets) { budget in
                        budgetRow(budget)
                    }
                } header: {
                    Text(verbatim: serverHost)
                } footer: {
                    if budgetStore.remoteBudgetsLoadFailed, !budgetStore.isLoading {
                        Text("Couldn't load your budgets from the server. Check your connection, then tap Refresh Budgets.")
                    } else {
                        Text("The budget you choose is downloaded to this device, so it works offline.")
                    }
                }
            }

            Section {
                BudgetSelectionActions()
            }

            Section {
                NavigationLink("Connection & Data") {
                    ConnectionDataSettingsView()
                }
                .disabled(budgetStore.isLoading || budgetStore.downloadingBudgetId != nil)
                .accessibilityIdentifier("onboarding.connection")
                NavigationLink("Support") {
                    SupportView()
                }
                .accessibilityIdentifier("onboarding.support")
            }
        }
        .readableWidth()
        .navigationTitle(String(localized: "Choose a Budget"))
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button(String(localized: "Disconnect")) { showingDisconnect = true }
                    .disabled(budgetStore.isLoading || budgetStore.downloadingBudgetId != nil)
                    .accessibilityIdentifier("onboarding.disconnect")
                    // On the button, so an iPad's popover points at it.
                    .confirmationDialog(
                        String(localized: "Disconnect and remove data?"),
                        isPresented: $showingDisconnect,
                        titleVisibility: .visible
                    ) {
                        Button(String(localized: "Disconnect & Remove Data"), role: .destructive) {
                            Task { await budgetStore.logout() }
                        }
                        Button(String(localized: "Cancel"), role: .cancel) {}
                    } message: {
                        Text(String(localized: "Signs out and deletes this device's copy of your budgets. Any changes that haven't synced to the server yet will be lost. Your data on the server is not affected."))
                    }
            }
        }
        .refreshable { await budgetStore.fetchRemoteBudgets() }
        // A failure is reported on the screen itself, so it needs no alert.
        .task { await budgetStore.fetchRemoteBudgets(inBackground: true) }
        .sheet(item: $budgetToUnlock) { budget in
            EncryptionPasswordSheet(budget: budget, budgetStore: budgetStore)
        }
    }

    @ViewBuilder
    private var emptyState: some View {
        let failed = budgetStore.remoteBudgetsLoadFailed
        ContentUnavailableView {
            Label(
                failed ? String(localized: "Couldn't Load Budgets") : String(localized: "No Budgets"),
                systemImage: failed ? "exclamationmark.triangle" : "wallet.bifold"
            )
        } description: {
            Text(failed
                ? String(localized: "Couldn't load your budgets from the server. Check your connection, then tap Refresh Budgets.")
                : String(localized: "No budgets were found on your server. Tap Create New Budget to make one, or Refresh Budgets if you've created one elsewhere."))
        }
    }

    private func budgetRow(_ budget: BudgetStore.RemoteBudget) -> some View {
        Button {
            budgetToUnlock = budgetStore.openRemoteBudget(budget)
        } label: {
            HStack {
                // Color.primary, not .primary: a List tints a button's label.
                Label {
                    Text(budget.name)
                        .foregroundStyle(Color.primary)
                } icon: {
                    Image(systemName: "wallet.bifold")
                }
                Spacer()
                if budgetStore.downloadingBudgetId == budget.id {
                    ProgressView()
                } else {
                    if budget.isEncrypted {
                        let encrypted = Label(String(localized: "Encrypted"), systemImage: "lock.fill")
                        // Only the lock at accessibility sizes, or the word
                        // crowds out the budget's name.
                        Group {
                            if dynamicTypeSize.isAccessibilitySize {
                                encrypted.labelStyle(.iconOnly)
                            } else {
                                encrypted
                            }
                        }
                        .font(.subheadline)
                        .foregroundStyle(Color.secondary)
                    }
                    // A list tints a button's label; a disclosure chevron is
                    // grey. Dropped at accessibility sizes for the name's sake.
                    if !dynamicTypeSize.isAccessibilitySize {
                        Image(systemName: "chevron.right")
                            .font(.footnote.bold())
                            .foregroundStyle(Color(.tertiaryLabel))
                            .accessibilityHidden(true)
                    }
                }
            }
        }
        .disabled(budgetStore.isLoading || budgetStore.downloadingBudgetId != nil)
        .accessibilityIdentifier("onboarding.budget.\(budget.id)")
    }
}
