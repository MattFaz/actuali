import SwiftUI

/// The More menu's budget file switcher, titled with the open budget.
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
            if currentRemoteBudget == nil {
                Label(currentName, systemImage: "checkmark")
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
                Text("Connect to server to switch budgets")
            }
        } label: {
            Label("Switch Budget", systemImage: "arrow.left.arrow.right")
            Text(verbatim: currentName)
        }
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
