import SwiftUI

/// The items of the Budget tab's More menu, most used first. Presentations
/// belong to `BudgetView`: one attached in here would go with the menu when it
/// closes.
struct BudgetMoreMenu: View {
    @EnvironmentObject private var budgetStore: BudgetStore

    let canAddCategory: Bool
    let monthNote: EntityNote
    let perform: (BudgetMenuAction) -> Void

    var body: some View {
        if let budget = budgetStore.currentBudgetMonth {
            Section {
                Button("New Category", systemImage: "tag") { perform(.newCategory) }
                    .disabled(!canAddCategory)
                Button("New Group", systemImage: "folder.badge.plus") { perform(.newGroup) }
                Button("Reorder", systemImage: "arrow.up.arrow.down") { perform(.reorder) }
            }

            Section {
                if monthNote.supported {
                    Button {
                        perform(.editMonthNote)
                    } label: {
                        Label("Month Note", systemImage: "note.text")
                        if !monthNote.isEmpty {
                            Text(monthNote.text)
                        }
                    }
                }
                Button("Copy Last Month's Budget", systemImage: "doc.on.doc") { perform(.copyLastMonth) }
                Button("Set Budgets to Zero", systemImage: "0.circle") { perform(.setToZero) }
                BudgetTemplatesMenu(offersCleanup: !budget.isTrackingBudget, perform: perform)
            }
        }

        Section {
            BudgetViewMenu(perform: perform)
        }
    }
}

#Preview {
    NavigationStack {
        Text("Budget")
            .toolbar {
                MoreToolbarMenu {
                    BudgetMoreMenu(canAddCategory: true, monthNote: .unsupported, perform: { _ in })
                }
            }
    }
    .environmentObject(BudgetStore.previewInstance())
}
