import SwiftUI

/// The Budget tab's menu, opened from the app mark: every budget-wide control in one place.
struct BudgetActionsMenu: View {
    @EnvironmentObject private var budgetStore: BudgetStore
    @State private var budgetToUnlock: BudgetStore.RemoteBudget?

    var hasBudget = true
    var onNewCategory: () -> Void
    var canAddCategory = true
    var onNewGroup: () -> Void
    var onToggleReorder: () -> Void
    var onExpandAllGroups: () -> Void
    var onCollapseAllGroups: () -> Void
    var isReordering = false
    var showHiddenCategories: Binding<Bool>
    var onCopyPreviousMonthBudget: () -> Void
    var onSetBudgetsToZero: () -> Void
    var onTemplateAction: (BudgetStore.GoalTemplateAction) -> Void
    var onCleanup: () -> Void
    var monthNote: EntityNote = .unsupported
    var onEditMonthNote: () -> Void
    var onEditDisplayOptions: () -> Void

    var body: some View {
        let currentLocalBudget = budgetStore.currentLocalBudget
        let currentCloudFileID = budgetStore.currentCloudFileId()
        let currentBudgetName = currentCloudFileID.flatMap { cloudFileID in
            budgetStore.remoteBudgets.first { $0.id == cloudFileID }?.name
        } ?? currentLocalBudget?.budgetName ?? String(localized: "Current Budget")

        Menu {
            if budgetStore.currentBudgetId != nil {
                budgetSelectionMenu(
                    currentBudgetName: currentBudgetName,
                    currentCloudFileID: currentCloudFileID
                )
            }

            if hasBudget {
                Section { budgetTypeMenu }
                Section { budgetActionsMenu }
            }

            Section {
                styleMenu
                if hasBudget {
                    categoriesMenu
                }
            }

            Section {
                if hasBudget, monthNote.supported {
                    Button(action: onEditMonthNote) {
                        Label("Month note", systemImage: "note.text")
                        if !monthNote.isEmpty {
                            Text(monthNote.text)
                        }
                    }
                    .accessibilityIdentifier("budget.monthNote")
                }
                Button(action: onEditDisplayOptions) {
                    Label("Display options", systemImage: "slider.horizontal.3")
                }
                .accessibilityIdentifier("budgetOptions.budgetView")
            }
        } label: {
            Image("ActualiMark")
                .renderingMode(.template)
                .resizable()
                .scaledToFit()
                .frame(width: 23, height: 23)
        }
        .accessibilityLabel("Actuali menu")
        .accessibilityIdentifier("budget.actionsMenu")
        .sheet(item: $budgetToUnlock) { budget in
            EncryptionPasswordSheet(budget: budget, budgetStore: budgetStore)
        }
        .task(id: budgetStore.isConnected) {
            guard budgetStore.isConnected, budgetStore.remoteBudgets.isEmpty else { return }
            await budgetStore.fetchRemoteBudgets()
        }
    }

    private var styleMenu: some View {
        Menu {
            Picker("Style", selection: $budgetStore.budgetDisplayStyle) {
                Label("Clean", systemImage: "list.bullet.rectangle")
                    .tag(BudgetDisplayStyle.clean)
                Label("Compact", systemImage: "list.bullet")
                    .tag(BudgetDisplayStyle.compact)
            }
            .pickerStyle(.inline)
        } label: {
            Label("Style", systemImage: "rectangle.grid.1x2")
        }
    }

    private var budgetTypeMenu: some View {
        Menu {
            Picker("Budget type", selection: Binding(
                get: { budgetStore.budgetType },
                set: { type in Task { await budgetStore.setBudgetType(type) } }
            )) {
                Text("Envelope budget").tag(BudgetType.envelope)
                Text("Tracking budget").tag(BudgetType.tracking)
            }
        } label: {
            Label("Budget type", systemImage: "wallet.bifold")
            Text(budgetStore.budgetType == .envelope ? "Envelope budget" : "Tracking budget")
        }
        .disabled(budgetStore.isLoading)
        .accessibilityIdentifier("budgetMenu.budgetType")
    }

    private var budgetActionsMenu: some View {
        Menu {
            Section {
                Button(action: onCopyPreviousMonthBudget) {
                    Label("Copy last month's budget", systemImage: "doc.on.doc")
                }
                .accessibilityIdentifier("budget.copyPreviousMonthBudget")
                Button(action: onSetBudgetsToZero) {
                    Label("Set budgets to zero", systemImage: "0.circle")
                }
            }

            if budgetStore.currentBudgetMonth?.isTrackingBudget == false {
                Section {
                    Button(action: onCleanup) {
                        Label("End of Month Cleanup", systemImage: "arrow.3.trianglepath")
                    }
                    .disabled(!budgetStore.goalTemplatesEnabled)
                }
            }

            // Visible but disabled until Goal Templates is enabled in More.
            Section {
                Button { onTemplateAction(.check) } label: {
                    Label("Check Templates", systemImage: "checkmark.seal")
                }
                Button { onTemplateAction(.apply) } label: {
                    Label("Apply Budget Template", systemImage: "wand.and.stars")
                }
                Button { onTemplateAction(.overwrite) } label: {
                    Label("Overwrite with Budget Template", systemImage: "wand.and.stars.inverse")
                }
            }
            .disabled(!budgetStore.goalTemplatesEnabled)
        } label: {
            Label("Budget actions", systemImage: "sparkles")
        }
        .accessibilityIdentifier("budgetMenu.actions")
    }

    private var categoriesMenu: some View {
        Menu {
            Section {
                Button(action: onNewCategory) {
                    Label("New Category", systemImage: "tag")
                }
                .disabled(!canAddCategory)

                Button(action: onNewGroup) {
                    Label("New Group", systemImage: "folder")
                }
                .accessibilityLabel("New Category Group")

                Button(action: onToggleReorder) {
                    Label(
                        isReordering ? "Done Reordering" : "Reorder Items",
                        systemImage: isReordering ? "checkmark" : "arrow.up.arrow.down"
                    )
                }
                .accessibilityIdentifier("budgetOptions.reorder")
            }

            Section {
                Button(action: onExpandAllGroups) {
                    Label("Expand Groups", systemImage: "chevron.down")
                }
                .accessibilityIdentifier("budgetActions.expandGroups")

                Button(action: onCollapseAllGroups) {
                    Label("Collapse Groups", systemImage: "chevron.right")
                }
                .accessibilityIdentifier("budgetActions.collapseGroups")
            }

            Section {
                Toggle(isOn: showHiddenCategories) {
                    Label("Hidden Categories", systemImage: "eye")
                }
                .accessibilityLabel("Show Hidden Categories")
                .accessibilityIdentifier("budgetActions.showHiddenCategories")
            }
        } label: {
            Label("Categories & groups", systemImage: "tag")
        }
        .accessibilityIdentifier("budgetMenu.categories")
    }

    private func budgetSelectionMenu(
        currentBudgetName: String,
        currentCloudFileID: String?
    ) -> some View {
        let hasCurrentRemoteBudget = currentCloudFileID.map { cloudFileID in
            budgetStore.remoteBudgets.contains { $0.id == cloudFileID }
        } ?? false

        return Menu {
            if !hasCurrentRemoteBudget {
                Button {} label: {
                    Label(currentBudgetName, systemImage: "checkmark")
                }
                .disabled(true)
                .accessibilityIdentifier("budgetActions.selectedBudget")
            }

            if budgetStore.remoteBudgets.isEmpty {
                if budgetStore.isConnected {
                    Button("Refresh Budgets") {
                        Task { await budgetStore.fetchRemoteBudgets() }
                    }
                    .disabled(budgetStore.isLoading)
                } else {
                    Button("Connect to server to switch budgets") {}
                        .disabled(true)
                }
            } else {
                ForEach(budgetStore.remoteBudgets) { budget in
                    let isCurrent = currentCloudFileID.map { budget.id == $0 } ?? false

                    Button {
                        if let lockedBudget = budgetStore.openRemoteBudget(budget) {
                            budgetToUnlock = lockedBudget
                        }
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
            }
        } label: {
            Label("Switch budget", systemImage: "folder")
            Text(verbatim: currentBudgetName)
        }
        .accessibilityIdentifier("budgetActions.budgetPicker")
    }
}

#Preview {
    NavigationStack {
        Text("Budget")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    BudgetActionsMenu(
                        onNewCategory: {},
                        onNewGroup: {},
                        onToggleReorder: {},
                        onExpandAllGroups: {},
                        onCollapseAllGroups: {},
                        showHiddenCategories: .constant(false),
                        onCopyPreviousMonthBudget: {},
                        onSetBudgetsToZero: {},
                        onTemplateAction: { _ in },
                        onCleanup: {},
                        onEditMonthNote: {},
                        onEditDisplayOptions: {}
                    )
                }
            }
    }
    .environmentObject(BudgetStore.previewInstance())
}
