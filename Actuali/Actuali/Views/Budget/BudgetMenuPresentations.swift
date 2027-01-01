import SwiftUI

/// What the Budget tab's menus bring up: the password for an encrypted budget,
/// and the question before a month's amounts are replaced.
struct BudgetMenuPresentations: ViewModifier {
    @EnvironmentObject private var budgetStore: BudgetStore
    @Environment(\.locale) private var locale

    let month: String
    @Binding var budgetToUnlock: BudgetStore.RemoteBudget?
    @Binding var confirmingReplacement: Bool
    let pendingReplacement: BudgetMenuAction?
    let onReplace: (BudgetMenuAction) -> Void

    func body(content: Content) -> some View {
        content
            .sheet(item: $budgetToUnlock) { budget in
                EncryptionPasswordSheet(budget: budget, budgetStore: budgetStore)
            }
            // The menu lists the server's budgets, so have them before it opens.
            .task(id: budgetStore.isConnected) {
                guard budgetStore.isConnected, budgetStore.remoteBudgets.isEmpty else { return }
                await budgetStore.fetchRemoteBudgets(inBackground: true)
            }
            // An alert, because it needs no source: the system's overflow menu
            // can't host a confirmation dialog, and one attached elsewhere
            // points at something the user didn't tap.
            .alert(
                pendingReplacement?.replacementTitle.map { Text($0) } ?? Text(verbatim: ""),
                isPresented: $confirmingReplacement,
                presenting: pendingReplacement
            ) { action in
                Button("Cancel", role: .cancel) {}
                Button("Replace", role: .destructive) { onReplace(action) }
            } message: { _ in
                Text("This replaces the amounts already budgeted for \(MonthPicker.title(for: month, locale: locale)).")
            }
    }
}
