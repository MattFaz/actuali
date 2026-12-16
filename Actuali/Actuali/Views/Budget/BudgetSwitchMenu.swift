import SwiftUI

/// The Budget tab's Actuali button: opens another of the server's budgets.
struct BudgetSwitchMenu: View {
    @EnvironmentObject private var budgetStore: BudgetStore

    /// Set when the chosen budget still needs its encryption password.
    @Binding var budgetToUnlock: BudgetStore.RemoteBudget?

    var body: some View {
        let currentFileID = budgetStore.currentCloudFileId()
        let currentRemoteBudget = budgetStore.remoteBudgets.first { $0.id == currentFileID }
        let currentName = currentRemoteBudget?.name
            ?? budgetStore.currentLocalBudget?.budgetName
            ?? String(localized: "Current Budget")

        Menu {
            Section("Switch Budget") {
                if currentRemoteBudget == nil {
                    Button {} label: {
                        Label(currentName, systemImage: "checkmark")
                    }
                    .disabled(true)
                }

                if !budgetStore.remoteBudgets.isEmpty {
                    ForEach(budgetStore.remoteBudgets) { budget in
                        let isCurrent = budget.id == currentFileID

                        Button {
                            open(budget)
                        } label: {
                            if isCurrent {
                                Label(budget.name, systemImage: "checkmark")
                            } else if budget.isEncrypted {
                                Label(budget.name, systemImage: "lock.fill")
                            } else {
                                Text(budget.name)
                            }
                        }
                        .accessibilityIdentifier("budgetActions.budget.\(budget.id)")
                        .accessibilityAddTraits(isCurrent ? .isSelected : [])
                        .disabled(isCurrent || budgetStore.downloadingBudgetId != nil)
                    }
                } else if budgetStore.isConnected {
                    Button("Refresh Budgets", action: refresh)
                        .disabled(budgetStore.isLoading)
                } else {
                    Button("Connect to server to switch budgets") {}
                        .disabled(true)
                }
            }
        } label: {
            // Not a Label: with this image as its icon, iOS 27 moved the button
            // into the More menu and the month title disappeared.
            Image("ActualiMark")
                .renderingMode(.template)
                .resizable()
                .scaledToFit()
                .frame(width: 23, height: 23)
        }
        .accessibilityLabel("Switch Budget")
        .accessibilityValue(currentName)
    }

    private func open(_ budget: BudgetStore.RemoteBudget) {
        if let lockedBudget = budgetStore.openRemoteBudget(budget) {
            budgetToUnlock = lockedBudget
        }
    }

    private func refresh() {
        Task { await budgetStore.fetchRemoteBudgets() }
    }
}
