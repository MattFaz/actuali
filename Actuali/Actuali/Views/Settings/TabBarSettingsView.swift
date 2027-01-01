import SwiftUI

/// Chooses and orders the pages in the tab bar.
struct TabBarSettingsView: View {
    @EnvironmentObject private var budgetStore: BudgetStore
    @Environment(\.locale) private var locale

    private var otherPages: [AppTab] {
        AppTab.allCases.filter { !budgetStore.tabBar.contains($0) }
    }

    var body: some View {
        List {
            Section {
                ForEach(budgetStore.tabBar) { tab in
                    Label(tab.label(locale: locale), systemImage: tab.systemImage)
                        .deleteDisabled(budgetStore.tabBar.count == 1)
                        .accessibilityIdentifier("tabBarSettings.shown.\(tab.rawValue)")
                }
                .onMove { budgetStore.tabBar.move(fromOffsets: $0, toOffset: $1) }
                .onDelete { budgetStore.tabBar.remove(atOffsets: $0) }
            } footer: {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Choose up to four pages. More always comes last and leads to the pages you leave out.")
                    // Before iOS 27 it floats whatever the bar holds.
                    if #available(iOS 27.0, *) {
                        Text("With four pages, the add button floats over the page instead of sitting beside the tab bar.")
                    }
                }
            }

            if !otherPages.isEmpty {
                Section("Other Pages") {
                    // Not the ids of the rows above: iOS 18 would move the row up as
                    // it is, without its remove button and drag handle.
                    ForEach(otherPages, id: \.tabTag) { tab in
                        Button {
                            withAnimation { budgetStore.tabBar.append(tab) }
                        } label: {
                            HStack {
                                Image(systemName: "plus.circle.fill")
                                    .foregroundStyle(.green)
                                    .accessibilityLabel("Add")
                                Label(tab.label(locale: locale), systemImage: tab.systemImage)
                            }
                        }
                        .accessibilityIdentifier("tabBarSettings.add.\(tab.rawValue)")
                    }
                }
                .disabled(budgetStore.tabBar.count >= AppTab.maxInBar)
            }
        }
        .environment(\.editMode, .constant(.active))
        .readableWidth()
        .navigationTitle("Tab Bar")
        .navigationBarTitleDisplayMode(.inline)
    }
}

#Preview {
    NavigationStack {
        TabBarSettingsView()
            .environmentObject(BudgetStore.previewInstance())
    }
}
