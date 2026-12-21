import SwiftUI

/// One category's month, laid out as Actua's Category details: the balance in
/// a hero card above Budgeted and Spent, then the actions (Budget, Move Money,
/// Quick Assign), the settings (goal, note, rollover, Include in Spent) and
/// the month's recent activity. Rename, Hide and Delete sit in the More menu.
/// On iOS 26 the hero is accent-tinted Liquid Glass, as Actua's is a tinted
/// container.
struct CategoryBudgetDetailSheet: View {
    @EnvironmentObject var budgetStore: BudgetStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    /// The category as tapped; `live` follows the store, so the hero updates
    /// as the actions below write.
    let category: CategoryBudget

    @State private var path: [CategoryTransactionsDestination] = []
    @State private var note: EntityNote = .unsupported
    @State private var history: [CategoryBudget] = []
    /// Nil until the first load, so the empty row doesn't flash before it.
    @State private var recent: [Transaction]?
    @State private var rolloverEnabled: Bool
    @State private var isSavingRollover = false
    @State private var isApplyingSuggestion = false
    @State private var isApplyingTemplate = false
    @State private var editingNote = false
    @State private var editingAutomations = false
    @State private var editingBudget: EditBudgetAmountTarget?
    @State private var transferContext: BudgetTransferContext?
    @State private var editingTransaction: Transaction?
    @State private var deletion: CategoryDeletionRequest?
    @State private var isRenaming = false
    @State private var renameText = ""
    @State private var failure: BudgetView.GoalTemplateResultAlert?

    /// How many of the month's transactions Recent Activity lists; All
    /// Transactions has the rest.
    private static let recentLimit = 5

    init(category: CategoryBudget) {
        self.category = category
        _rolloverEnabled = State(initialValue: category.carryoverEnabled)
    }

    private var live: CategoryBudget {
        guard let found = budgetStore.currentBudgetMonth?.allCategoryBudgets
            .first(where: { $0.categoryId == category.categoryId && $0.month == category.month })
        else { return category }
        return budgetStore.categoryForProgress(found)
    }

    private var isTracking: Bool {
        budgetStore.currentBudgetMonth?.isTrackingBudget == true
    }

    private var quickAssignSuggestions: [QuickAssignSuggestion] {
        live.quickAssignSuggestions(history: history)
    }

    var body: some View {
        NavigationStack(path: $path) {
            List {
                Section {
                    hero
                }
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)

                actionsSection
                settingsSection
                if budgetStore.goalTemplatesEnabled {
                    goalSection
                }
                recentSection
            }
            .listSectionSpacing(.compact)
            .navigationTitle(live.categoryName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    closeButton
                }
                MoreToolbarMenu {
                    moreMenuItems
                }
            }
            .navigationDestination(for: CategoryTransactionsDestination.self) { destination in
                CategoryTransactionsView(destination: destination)
            }
            // The note, history and recent activity load after the sheet is
            // up; their rows ease in instead of knocking the rest down.
            .animation(AppAnimation.appearance, value: note.supported)
            .animation(AppAnimation.appearance, value: recent?.map(\.id))
            // Keyed on the data version, so an edit, a sync or a quick add shows
            // here while the inspector stays open.
            .task(id: budgetStore.dataVersion) { await reloadSupportingDetails() }
            .sheet(isPresented: $editingNote, onDismiss: {
                Task { note = await budgetStore.fetchNote(id: category.categoryId) }
            }) {
                NoteEditorView(noteId: category.categoryId, title: live.categoryName, note: note.text)
            }
            .sheet(isPresented: $editingAutomations) {
                BudgetAutomationsSheet(categoryId: category.categoryId, month: category.month)
            }
            .sheet(item: $editingBudget) { target in
                EditBudgetAmountSheet(target: target)
            }
            .sheet(item: $transferContext) { context in
                BudgetTransferSheet(context: context)
            }
            .sheet(item: $editingTransaction) { transaction in
                AddTransactionView(editing: transaction)
            }
            .sheet(item: $deletion, onDismiss: dismissIfDeleted) { request in
                CategoryDeletionSheet(request: request)
            }
            .alert("Rename Category", isPresented: $isRenaming) {
                TextField("Category Name", text: $renameText)
                Button("Cancel", role: .cancel) {}
                Button("Save") { Task { await rename() } }
                    .disabled(BudgetView.renameName(renameText) == nil)
            }
            // An alert, not a row: the menu and the goal section can be far from
            // wherever a row would sit in the list.
            .alert(item: $failure) { failure in
                Alert(
                    title: Text(failure.title),
                    message: Text(failure.message),
                    dismissButton: .default(Text("OK"))
                )
            }
        }
    }

    // MARK: - Hero

    private var hero: some View {
        VStack(spacing: 14) {
            Text(MonthPicker.title(for: live.month, locale: locale))
                .font(.subheadline)
                .foregroundStyle(.secondary)
            VStack(spacing: 2) {
                Text(budgetStore.displayBalance(live.available))
                    .font(.system(.largeTitle, design: .rounded, weight: .bold))
                    .monospacedDigit()
                    .foregroundStyle(budgetStore.categoryBalanceColor(for: live))
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .contentTransition(.numericText())
                Text("Balance")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("categoryDetails.balance")
            if budgetStore.showsProgressBar(for: live) {
                CategoryProgressBar(category: live)
            }
            HStack(spacing: 0) {
                heroStat("Budgeted", amount: live.budgeted)
                Divider().frame(height: 32)
                heroStat("Spent", amount: live.spent)
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity)
        .modifier(CategoryHeroBackground())
        .animation(AppAnimation.amount, value: live.available)
    }

    private func heroStat(_ title: LocalizedStringKey, amount: Int) -> some View {
        VStack(spacing: 2) {
            Text(budgetStore.displayBalance(amount))
                .font(.headline)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .contentTransition(.numericText())
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }

    // MARK: - Actions

    private var actionsSection: some View {
        Section {
            Button {
                editingBudget = EditBudgetAmountTarget(category: live)
            } label: {
                LabeledContent {
                    Text(budgetStore.displayBalance(live.budgeted))
                        .monospacedDigit()
                } label: {
                    Label("Budget", systemImage: "plus.circle")
                }
            }
            .accessibilityIdentifier("categoryEditor.currentAmount")

            // Zero balance: nothing to move, nothing to cover, as on the row.
            // The month check: the transfer writes to the budget's month, and the
            // inspector can briefly outlive the month it was opened on.
            if live.available != 0, let budget = budgetStore.currentBudgetMonth, budget.month == live.month {
                Button {
                    transferContext = BudgetTransferContext(category: live, budget: budget)
                } label: {
                    Label(
                        BudgetCategoryAccessibility.contextMoveAction(isOverspent: live.isOverspent, locale: locale),
                        systemImage: "arrow.left.arrow.right"
                    )
                }
                .accessibilityIdentifier("categoryDetails.moveMoney")
            }

            quickAssignMenu
        } footer: {
            Text("Suggestions use this category's existing Actual history and replace the amount shown above.")
        }
        .tint(.primary)
    }

    /// Actua's Auto assign: one tap on a suggestion writes it, and the hero
    /// above shows the result, so the sheet stays open.
    private var quickAssignMenu: some View {
        Menu {
            if quickAssignSuggestions.isEmpty {
                Text("No suggestions available")
            }
            ForEach(quickAssignSuggestions) { suggestion in
                Button {
                    Task { await apply(suggestion) }
                } label: {
                    Text(Self.quickAssignTitle(
                        for: suggestion.kind,
                        isTracking: isTracking,
                        historyCount: history.count,
                        locale: locale,
                        bundle: .main
                    ))
                    Text(budgetStore.displayBalance(suggestion.amount))
                }
                .accessibilityIdentifier("categoryEditor.quickAssign.\(suggestion.kind.rawValue)")
            }
        } label: {
            Label {
                Text(ReportStrings.text(isTracking ? "Quick Budget" : "Quick Assign", locale: locale, bundle: .main))
            } icon: {
                Image(systemName: "bolt")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .disabled(isApplyingSuggestion)
        .accessibilityIdentifier("categoryEditor.quickAssignHeader")
    }

    // MARK: - Settings

    private var settingsSection: some View {
        Section {
            if note.supported {
                Button {
                    editingNote = true
                } label: {
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Note")
                            if note.isEmpty {
                                Text("Add Note")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            } else {
                                Text(NoteLinkText.attributed(note.text))
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(3)
                            }
                        }
                    } icon: {
                        Image(systemName: "note.text")
                    }
                }
                .tint(.primary)
                .accessibilityIdentifier("categoryEditor.note")
            }

            // The binding, not onChange, kicks off the write: a failed save
            // reverts the state directly, which must not re-save. The guard
            // covers a second tap landing before .disabled re-renders, so two
            // writes can't race for the same rows.
            Toggle(isOn: Binding(
                get: { rolloverEnabled },
                set: { enabled in
                    guard !isSavingRollover else { return }
                    isSavingRollover = true
                    rolloverEnabled = enabled
                    Task { await saveRollover(enabled) }
                }
            )) {
                settingLabel("Rollover Overspending", systemImage: "arrow.uturn.forward", caption: rolloverCaption)
            }
            .disabled(isSavingRollover)
            .accessibilityIdentifier("categoryEditor.rollover")

            Toggle(isOn: Binding(
                get: { budgetStore.isCategoryIncludedInSpent(category.categoryId) },
                set: { budgetStore.setCategoryIncludedInSpent($0, categoryId: category.categoryId) }
            )) {
                settingLabel(
                    "Include in Spent",
                    systemImage: "sum",
                    caption: String(localized: "Excluded categories stay in the budget and transaction totals, but are left out of Spent, Saved, and Net on the Budget and Accounts tabs.")
                )
            }
            .accessibilityIdentifier("categoryEditor.includeInSpent")
        }
    }

    private var rolloverCaption: String {
        let month = MonthPicker.title(for: category.month, locale: locale)
        return isTracking
            ? ReportStrings.format("Carry this category's balance into next month. Applies from %@ onward.", month, locale: locale, bundle: .main)
            : ReportStrings.format("Carry overspending into next month instead of taking it from To Budget. Applies from %@ onward.", month, locale: locale, bundle: .main)
    }

    /// Actua's settings row: the setting, its effect underneath in small type.
    private func settingLabel(_ title: LocalizedStringKey, systemImage: String, caption: String) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(caption)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        } icon: {
            Image(systemName: systemImage)
        }
    }

    /// Goal status mirroring the web's balance tooltip: funding state against
    /// the goal, the goal type (long-term `#goal` vs template automation), and
    /// the tracked amount. Templates are set in the category note (`#template`
    /// / `#goal` lines) and applied from the month's template actions.
    private var goalSection: some View {
        Section(
            content: {
                if let goal = live.goal, let difference = live.differenceToGoal {
                    LabeledContent(ReportStrings.text("Status", locale: locale, bundle: .main)) {
                        if difference == 0 {
                            Text("Fully Funded").foregroundStyle(.green)
                        } else if difference > 0 {
                            Text(ReportStrings.format("Overfunded (%@)", budgetStore.displayBalance(difference), locale: locale, bundle: .main))
                                .foregroundStyle(.green)
                        } else {
                            Text(ReportStrings.format("Underfunded (%@)", budgetStore.displayBalance(difference), locale: locale, bundle: .main))
                                .foregroundStyle(.orange)
                        }
                    }
                    LabeledContent(ReportStrings.text("Goal Type", locale: locale, bundle: .main), value: ReportStrings.text(live.longGoal ? "Goal" : "Automation", locale: locale, bundle: .main))
                    LabeledContent(ReportStrings.text("Goal", locale: locale, bundle: .main)) {
                        Text(budgetStore.displayBalance(goal)).monospacedDigit()
                    }
                    LabeledContent(ReportStrings.text(live.longGoal ? "Balance" : "Budgeted", locale: locale, bundle: .main)) {
                        Text(budgetStore.displayBalance(live.goalTrackedAmount))
                            .monospacedDigit()
                    }
                }
                if budgetStore.goalTemplatesUIEnabled {
                    Button {
                        editingAutomations = true
                    } label: {
                        Label("Edit Automations", systemImage: "slider.horizontal.3")
                    }
                }
                Button {
                    Task { await applyTemplate() }
                } label: {
                    Label("Apply Budget Template", systemImage: "wand.and.stars")
                }
                .disabled(isApplyingTemplate)
            },
            header: {
                Text("Goal")
            },
            footer: {
                if live.goal == nil, !budgetStore.goalTemplatesUIEnabled {
                    Text("Define templates with #template or #goal lines in this category's note, then apply them here.")
                }
            }
        )
    }

    // MARK: - Recent activity

    private var recentSection: some View {
        Section {
            if recent?.isEmpty == true {
                Text("No transactions")
                    .foregroundStyle(.secondary)
            }
            ForEach(recent ?? []) { transaction in
                // Split children open nothing: the edit form has no split
                // support, as in the category's transaction list.
                if transaction.parentId == nil {
                    Button {
                        editingTransaction = transaction
                    } label: {
                        TransactionRow(transaction: transaction, showDate: true)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                } else {
                    TransactionRow(transaction: transaction, showDate: true)
                }
            }
        } header: {
            HStack {
                Text("Recent Activity")
                Spacer()
                Button("All Transactions") {
                    path.append(transactionsDestination(month: nil))
                }
                .font(.subheadline)
                .accessibilityIdentifier("categoryDetails.allTransactions")
            }
            .textCase(nil)
        }
    }

    // MARK: - More menu

    @ViewBuilder
    private var moreMenuItems: some View {
        Button {
            renameText = live.categoryName
            isRenaming = true
        } label: {
            Label("Rename Category", systemImage: "pencil")
        }
        .accessibilityIdentifier("categoryDetails.rename")
        Button {
            path.append(transactionsDestination(month: category.month))
        } label: {
            Label("Transactions This Month", systemImage: "list.bullet")
        }
        Button {
            Task { await setHidden(!live.hidden) }
        } label: {
            Label(
                BudgetCategoryAccessibility.contextVisibility(isHidden: live.hidden, locale: locale),
                systemImage: live.hidden ? "eye" : "eye.slash"
            )
        }
        Divider()
        Button(role: .destructive) {
            Task { await requestDelete() }
        } label: {
            Label("Delete Category", systemImage: "trash")
        }
        .accessibilityIdentifier("categoryDetails.delete")
    }

    @ViewBuilder
    private var closeButton: some View {
        if #available(iOS 26.0, *) {
            Button(role: .close) { dismiss() }
                .accessibilityIdentifier("categoryDetails.close")
        } else {
            Button("Done") { dismiss() }
                .accessibilityIdentifier("categoryDetails.close")
        }
    }

    private func transactionsDestination(month: String?) -> CategoryTransactionsDestination {
        CategoryTransactionsDestination(categoryId: category.categoryId, categoryName: live.categoryName, month: month)
    }

    // MARK: - Writes

    private func reloadSupportingDetails() async {
        async let fetchedNote = budgetStore.fetchNote(id: category.categoryId)
        async let fetchedHistory = budgetStore.budgetHistory(for: category)
        async let fetchedMonth = budgetStore.fetchCategoryTransactions(categoryId: category.categoryId, month: category.month)
        let loaded = await (note: fetchedNote, history: fetchedHistory, month: fetchedMonth)
        guard !Task.isCancelled else { return }
        note = loaded.note
        history = loaded.history
        recent = Array(loaded.month.prefix(Self.recentLimit))
    }

    private func report(_ error: any Error) {
        failure = .init(
            title: ReportStrings.text("Something Went Wrong", locale: locale, bundle: .main),
            message: error.localizedDescription
        )
    }

    private func apply(_ suggestion: QuickAssignSuggestion) async {
        isApplyingSuggestion = true
        do {
            try await budgetStore.setBudgetAmount(
                month: category.month,
                categoryId: category.categoryId,
                amountCents: suggestion.amount
            )
        } catch {
            report(error)
        }
        isApplyingSuggestion = false
    }

    private func applyTemplate() async {
        isApplyingTemplate = true
        let outcome = await budgetStore.runGoalTemplates(
            month: category.month, action: .apply, categoryId: category.categoryId
        )
        isApplyingTemplate = false
        // The hero shows an applied template.
        if case .applied = outcome {
            return
        }
        failure = BudgetView.templateAlert(outcome, singleCategory: true, locale: locale, bundle: .main)
    }

    /// Writes immediately, like the web's balance menu.
    private func saveRollover(_ enabled: Bool) async {
        do {
            try await budgetStore.setBudgetCarryover(
                month: category.month,
                categoryId: category.categoryId,
                enabled: enabled
            )
        } catch {
            report(error)
            rolloverEnabled = !enabled
        }
        isSavingRollover = false
    }

    private func rename() async {
        guard let name = BudgetView.renameName(renameText), name != live.categoryName else { return }
        do {
            try await budgetStore.renameCategory(id: category.categoryId, name: name, month: category.month)
        } catch {
            report(error)
        }
    }

    private func setHidden(_ hidden: Bool) async {
        do {
            try await budgetStore.setCategoryHidden(id: category.categoryId, hidden: hidden, month: category.month)
        } catch {
            report(error)
        }
    }

    private func requestDelete() async {
        // A failed preflight must not allow existing history or balances to
        // be deleted without a destination.
        let requiresTransfer = await (try? budgetStore.categoryRequiresTransfer(id: category.categoryId)) ?? true
        deletion = CategoryDeletionRequest(
            id: category.categoryId,
            name: live.categoryName,
            categoryIds: [category.categoryId],
            isIncome: false,
            kind: .category,
            month: category.month,
            requiresTransfer: requiresTransfer
        )
    }

    /// The deletion sheet closes itself either way; only a deleted category
    /// takes this sheet with it.
    private func dismissIfDeleted() {
        let exists = budgetStore.currentBudgetMonth?.allCategoryBudgets
            .contains { $0.categoryId == category.categoryId } ?? false
        if !exists {
            dismiss()
        }
    }

    nonisolated static func quickAssignTitle(
        for kind: QuickAssignSuggestion.Kind,
        isTracking: Bool,
        historyCount: Int,
        locale: Locale,
        bundle: Bundle
    ) -> String {
        switch kind {
        case .spentLastMonth: ReportStrings.text("Spent Last Month", locale: locale, bundle: bundle)
        case .averageSpent: ReportStrings.localized("Average Spent (\(historyCount) Months)", locale: locale, bundle: bundle)
        case .assignedLastMonth:
            isTracking
                ? ReportStrings.text("Budgeted Last Month", locale: locale, bundle: bundle)
                : ReportStrings.text("Assigned Last Month", locale: locale, bundle: bundle)
        case .resetAvailable:
            isTracking
                ? ReportStrings.text("Reset Balance to Zero", locale: locale, bundle: bundle)
                : ReportStrings.text("Reset Available to Zero", locale: locale, bundle: bundle)
        case .setToZero:
            isTracking
                ? ReportStrings.text("Set Budget to Zero", locale: locale, bundle: bundle)
                : ReportStrings.text("Set Assigned to Zero", locale: locale, bundle: bundle)
        }
    }
}

/// The hero's card: accent-tinted Liquid Glass on iOS 26, standing in for
/// Actua's tinted container, and the same tint as a fill before that.
private struct CategoryHeroBackground: ViewModifier {
    private let shape = RoundedRectangle(cornerRadius: 28, style: .continuous)

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.glassEffect(.regular.tint(Color.accentColor.opacity(0.18)), in: shape)
        } else {
            content.background(Color.accentColor.opacity(0.12), in: shape)
        }
    }
}
