import SwiftUI

/// The More menu's goal template actions. Visible but disabled until Goal
/// Templates is enabled in More → Transactions & Automation.
struct BudgetTemplatesMenu: View {
    @EnvironmentObject private var budgetStore: BudgetStore

    /// Tracking budgets have no To Budget for a cleanup to share out.
    let offersCleanup: Bool
    let perform: (BudgetMenuAction) -> Void

    var body: some View {
        Menu("Templates", systemImage: "list.clipboard") {
            Group {
                Section {
                    Button("Check", systemImage: "checkmark.seal") { perform(.checkTemplates) }
                    Button("Apply", systemImage: "wand.and.stars") { perform(.applyTemplates) }
                    Button("Overwrite", systemImage: "wand.and.stars.inverse") { perform(.overwriteWithTemplates) }
                }
                if offersCleanup {
                    Section {
                        Button("End of Month Cleanup", systemImage: "arrow.3.trianglepath") { perform(.cleanUpMonth) }
                    }
                }
            }
            .disabled(!budgetStore.goalTemplatesEnabled)
        }
    }
}
