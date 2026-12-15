import SwiftUI

/// The More menu's choices for how the table looks. In a submenu so that the
/// whole menu fits on screen: iOS caps its height, and longer ones hide their
/// last items below the edge.
struct BudgetViewMenu: View {
    @EnvironmentObject private var budgetStore: BudgetStore

    let perform: (BudgetMenuAction) -> Void

    var body: some View {
        Menu("View", systemImage: "list.bullet.indent") {
            if budgetStore.currentBudgetMonth != nil {
                Section {
                    Toggle("Show Hidden Categories", systemImage: "eye", isOn: $budgetStore.showHiddenCategories)
                    Button("Expand All Groups", systemImage: "chevron.down") { perform(.expandAllGroups) }
                    Button("Collapse All Groups", systemImage: "chevron.right") { perform(.collapseAllGroups) }
                }
            }
            Button("Display Options", systemImage: "slider.horizontal.3") { perform(.showDisplayOptions) }
        }
    }
}
