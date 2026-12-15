import SwiftUI

private let yearMonthFormatter: DateFormatter = {
    let formatter = DateFormatter()
    formatter.dateFormat = "yyyy-MM"
    return formatter
}()

enum BudgetCategoryAccessibility {
    static func details(category: String, locale: Locale, bundle: Bundle = .main) -> String {
        ReportStrings.format("Details for %@", category, locale: locale, bundle: bundle)
    }

    static func editBudget(category: String, locale: Locale, bundle: Bundle = .main) -> String {
        ReportStrings.format("Edit budgeted amount for %@", category, locale: locale, bundle: bundle)
    }

    static func monthTransactions(category: String, month: String, locale: Locale, bundle: Bundle = .main) -> String {
        ReportStrings.format("Transactions for %@ in %@", category, month, locale: locale, bundle: bundle)
    }

    static func balanceAction(category: String, isOverspent: Bool, locale: Locale, bundle: Bundle = .main) -> String {
        ReportStrings.format(
            isOverspent ? "Cover overspending for %@" : "Move money from %@",
            category,
            locale: locale,
            bundle: bundle
        )
    }

    static func visibility(isHidden: Bool, locale: Locale, bundle: Bundle = .main) -> String {
        ReportStrings.text(isHidden ? "Show" : "Hide", locale: locale, bundle: bundle)
    }

    static func progressBarVisibility(isHidden: Bool, locale: Locale, bundle: Bundle = .main) -> String {
        ReportStrings.text(isHidden ? "Show progress bar" : "Hide progress bar", locale: locale, bundle: bundle)
    }

    static func contextMoveAction(isOverspent: Bool, locale: Locale, bundle: Bundle = .main) -> String {
        ReportStrings.text(isOverspent ? "Cover Overspending" : "Move Money", locale: locale, bundle: bundle)
    }

    static func contextVisibility(isHidden: Bool, locale: Locale, bundle: Bundle = .main) -> String {
        ReportStrings.text(isHidden ? "Show Category" : "Hide Category", locale: locale, bundle: bundle)
    }
}

/// Insets applied to the two top summary surfaces. UI coverage checks their
/// rendered frames because List adds its own row and section insets.
enum TopBoxLayout {
    static let verticalContentMargin: CGFloat = 8
}

struct BudgetView: View {
    nonisolated static let uncategorizedFill = UIColor.systemBackground
    nonisolated static let incomeGroupCollapseID = "__income_group__"

    /// IDs controlled by Expand/Collapse All for the budget currently shown.
    /// Kept pure so the income-group participation has non-UI test coverage.
    nonisolated static func displayedGroupIDs(
        groupIDs: [String],
        hasIncome: Bool
    ) -> Set<String> {
        var ids = Set(groupIDs)
        if hasIncome {
            ids.insert(incomeGroupCollapseID)
        }
        return ids
    }

    @EnvironmentObject var budgetStore: BudgetStore
    @Environment(\.locale) private var locale
    @Environment(\.sideMargin) private var sideMargin
    @State private var targetSymbols: [String: String] = [:]
    @State private var selectedMonth = currentMonthString()
    @State private var editingBudgetAmount: EditBudgetAmountTarget?
    @State private var editingCategoryGroup: CategoryGroup?
    @State private var pendingCategoryDeletion: CategoryDeletionRequest?
    @State private var selectedCategory: CategoryBudget?
    @State private var renamingCategory: CategoryBudget?
    @State private var renameText = ""
    /// Reorder mode: every category and group shows a drag handle and can be
    /// dragged within or between groups, in either table style.
    @State private var isReordering = false
    @State private var transferContext: BudgetTransferContext?
    @State private var transactionsDestination: CategoryTransactionsDestination?
    @State private var newBudgetItem: NewBudgetItem?
    @State private var categoryFilter: BudgetCategoryFilter = .all
    @State private var templateResult: GoalTemplateResultAlert?
    @State private var isRunningBudgetAction = false
    @State private var monthNote: EntityNote = .unsupported
    /// The month `monthNote` was read for; nil until a read lands for the
    /// open budget file.
    @State private var monthNoteMonth: String?
    @State private var editingMonthNote = false
    @State private var editingBudgetViewOptions = false
    @State private var budgetToUnlock: BudgetStore.RemoteBudget?
    /// The menu action that is asking first, because it replaces amounts.
    @State private var pendingReplacement: BudgetMenuAction?
    @State private var confirmingReplacement = false
    // Not observed here: see DockObserver.
    @State private var dock = CompactDockTracker()

    @Environment(\.isWideLayout) private var isWideLayout

    /// Category details present as an inspector column beside the table in a
    /// wide window, and as the usual sheet everywhere else. Same gate as
    /// AccountsListView's split layout.
    private var usesInspector: Bool {
        isWideLayout
    }

    /// Comma-joined group ids the user has collapsed, PWA-style. Stored as a
    /// string because @AppStorage can't hold a Set directly.
    @AppStorage("collapsedBudgetGroups") private var collapsedGroupsStorage = ""

    private var collapsedGroups: Set<String> {
        Set(collapsedGroupsStorage.split(separator: ",").map(String.init))
    }

    private func toggleCollapsed(_ groupId: String) {
        var groups = collapsedGroups
        if !groups.insert(groupId).inserted {
            groups.remove(groupId)
        }
        collapsedGroupsStorage = groups.sorted().joined(separator: ",")
    }

    /// Expand/collapse all touch only the displayed budget's groups; ids
    /// remembered for other budget files stay put (GH #130).
    private func collapseAllGroups() {
        let displayedGroupIDs = Self.displayedGroupIDs(
            groupIDs: groupedCategories.map(\.id),
            hasIncome: budgetStore.currentBudgetMonth.map {
                !displayedIncomeCategories(in: $0).isEmpty
            } ?? false
        )
        let groups = collapsedGroups.union(displayedGroupIDs)
        collapsedGroupsStorage = groups.sorted().joined(separator: ",")
    }

    private func expandAllGroups() {
        let displayedGroupIDs = Self.displayedGroupIDs(
            groupIDs: groupedCategories.map(\.id),
            hasIncome: budgetStore.currentBudgetMonth.map {
                !displayedIncomeCategories(in: $0).isEmpty
            } ?? false
        )
        let groups = collapsedGroups.subtracting(displayedGroupIDs)
        collapsedGroupsStorage = groups.sorted().joined(separator: ",")
    }

    private var isCompact: Bool {
        budgetStore.budgetDisplayStyle == .compact
    }

    /// Shape for the "N uncategorized" link's background, matching the shape
    /// used elsewhere for each display style. The compact style keeps sharp
    /// corners since its rows sit edge-to-edge with no rounding.
    private var uncategorizedShape: AnyShape {
        switch budgetStore.budgetDisplayStyle {
        case .clean: AnyShape(RoundedRectangle(cornerRadius: 24))
        case .compact: AnyShape(Rectangle())
        }
    }

    var body: some View {
        NavigationStack {
            Group {
                if let budget = budgetStore.currentBudgetMonth {
                    let showGoals = budgetStore.goalTemplatesEnabled && budgetStore.showGoalIcons
                    loadedBudgetContent(budget)
                        .modifier(CategoryIconPicker(budgetID: budgetStore.currentBudgetId))
                        .environment(\.targetSymbols, targetSymbols)
                        .task(id: showGoals ? budgetStore.dataVersion : nil) {
                            guard showGoals else {
                                targetSymbols = [:]
                                return
                            }
                            let symbols = await budgetStore.categoryTargetSymbols()
                            guard !Task.isCancelled else { return }
                            targetSymbols = symbols
                        }
                } else if !budgetStore.isLoading {
                    ContentUnavailableView(
                        "No Budget Loaded",
                        systemImage: "chart.pie",
                        description: Text(ReportStrings.text("Go to More → Connection & Data to connect to your Actual Budget server", locale: locale, bundle: .main))
                    )
                }
            }
            .quickAddButton()
            // Keep the toolbar a fixed height above the pinned summary.
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { budgetToolbar }
            .onAppear {
                selectedMonth = budgetStore.lastViewedBudgetMonth ?? selectedMonth
            }
            .onChange(of: budgetStore.currentBudgetId) { _, _ in
                // The last file's note for the same month string isn't this
                // file's note.
                monthNoteMonth = nil
                selectedMonth = budgetStore.lastViewedBudgetMonth ?? Self.currentMonthString()
            }
            .onChange(of: selectedMonth) { _, newMonth in
                budgetStore.lastViewedBudgetMonth = newMonth
                Task {
                    await budgetStore.fetchBudgetMonth(newMonth)
                }
            }
            // Hiding the strip takes its filter with it — otherwise the table
            // stays filtered with no visible control to clear it.
            .onChange(of: budgetStore.showBudgetCheckInStrip) { _, isShown in
                if !isShown {
                    categoryFilter = .all
                }
            }
            // Keyed on the data version too, so a note synced in from Actual
            // shows without leaving the month.
            .task(id: [selectedMonth, String(budgetStore.dataVersion)]) {
                await reloadMonthNote()
            }
            .sheet(isPresented: $editingMonthNote, onDismiss: {
                Task { await reloadMonthNote() }
            }) {
                NoteEditorView(
                    noteId: EntityNote.monthNoteId(selectedMonth),
                    title: MonthPicker.title(for: selectedMonth, locale: locale),
                    note: displayedMonthNote.text
                )
            }
            .sheet(isPresented: $editingBudgetViewOptions) {
                BudgetViewSheet()
            }
            .modifier(BudgetMenuPresentations(
                month: selectedMonth,
                budgetToUnlock: $budgetToUnlock,
                confirmingReplacement: $confirmingReplacement,
                pendingReplacement: pendingReplacement,
                onReplace: run
            ))
            .sheet(item: $editingBudgetAmount) { target in
                EditBudgetAmountSheet(target: target)
            }
            .sheet(item: $editingCategoryGroup) { group in
                CategoryGroupSheet(group: group, month: selectedMonth)
            }
            .sheet(item: $pendingCategoryDeletion) { request in
                CategoryDeletionSheet(request: request)
            }
            // Compact only — in a wide window the inspector below presents
            // the same selection instead. The conditional binding also hands
            // an open presentation over to the other style on a window resize.
            .sheet(item: usesInspector ? .constant(nil) : $selectedCategory) { category in
                CategoryBudgetDetailSheet(category: category)
            }
            .inspector(isPresented: Binding(
                get: { usesInspector && selectedCategory != nil },
                set: {
                    if !$0 {
                        selectedCategory = nil
                    }
                }
            )) {
                if let category = selectedCategory {
                    // .id resets the editor's @State (name draft, history) when
                    // the selection moves to another category — unlike a sheet,
                    // the inspector stays mounted across selections, so without
                    // it the previous category's draft would linger.
                    // ponytail: `category` is the value captured at tap time, so
                    // amounts shown in Quick Assign can go stale if a sync lands
                    // while the column is open — same ceiling the sheet always
                    // had, just longer-lived. Upgrade path: re-resolve by
                    // categoryId+month from currentBudgetMonth at render.
                    CategoryBudgetDetailSheet(category: category)
                        .id(category.id)
                        .inspectorColumnWidth(min: 320, ideal: 380, max: 480)
                }
            }
            .sheet(item: $transferContext) { context in
                BudgetTransferSheet(context: context)
            }
            .sheet(item: $newBudgetItem) { item in
                switch item {
                case .category:
                    NewCategorySheet(groupId: firstSelectableGroupId ?? "")
                case .group:
                    CategoryGroupSheet()
                }
            }
            .navigationDestination(item: $transactionsDestination) { destination in
                CategoryTransactionsView(destination: destination)
            }
            .overlay {
                if budgetStore.isLoading {
                    ProgressView()
                }
            }
            .alert(item: $templateResult) { result in
                Alert(
                    title: Text(result.title),
                    message: Text(result.message),
                    dismissButton: .default(Text("OK"))
                )
            }
            .alert("Rename Category", isPresented: Binding(
                get: { renamingCategory != nil },
                set: {
                    if !$0 {
                        renamingCategory = nil
                    }
                }
            )) {
                // No accessibility identifiers on alert buttons: iOS drops
                // them inside native alerts, and setting one wraps the button
                // in a second AX node that makes label queries ambiguous.
                TextField("Category Name", text: $renameText)
                Button("Cancel", role: .cancel) {}
                Button("Save") { commitRename() }
                    .disabled(Self.renameName(renameText) == nil)
            }
        }
        .initialSyncBanner()
    }

    /// Outcome of a goal-template run, presented as an alert.
    struct GoalTemplateResultAlert: Identifiable {
        let id = UUID()
        let title: String
        let message: String
    }

    /// One group's rows, extracted from the `List` so the body stays within
    /// the compiler's type-check budget.
    @ViewBuilder
    private func groupSection(_ group: CategoryGroupSection) -> some View {
        let isCollapsed = collapsedGroups.contains(group.id)
        Section {
            if !isCollapsed {
                ForEach(group.categories) { row in
                    let category = budgetStore.categoryForProgress(row)
                    CompactCategoryBudgetRow(
                        category: category,
                        isHidden: category.hidden,
                        isDimmed: category.isEffectivelyHidden,
                        onSetHidden: {
                            setCategoryHidden(category.categoryId, hidden: $0)
                        },
                        showsSpent: budgetStore.showCompactSpentColumn,
                        showsBudgeted: budgetStore.showBudgetedAmounts,
                        showsProgressBars: budgetStore.showBudgetProgressBars
                            && category.showsProgressBar(hiding: budgetStore.hiddenBudgetProgressCategoryIDs),
                        showsStatusDots: budgetStore.showCategoryStatusDots,
                        onShowDetails: { selectedCategory = $0 },
                        onEditBudget: { editingBudgetAmount = EditBudgetAmountTarget(category: $0) },
                        onShowTransactions: showTransactions,
                        onMoveMoney: moveMoney,
                        onApplyTemplate: budgetStore.goalTemplatesEnabled
                            ? { runTemplates(.apply, for: $0) } : nil,
                        onRename: { beginRenaming($0) },
                        onDelete: { requestDeleteCategory(id: $0.categoryId, name: $0.categoryName, isIncome: false) }
                    )
                }
            }
        } header: {
            DockObserver(dock) { docked in
                CompactBudgetGroupHeader(
                    name: group.name,
                    isCollapsed: isCollapsed,
                    isHidden: group.isHidden,
                    onSetHidden: {
                        setCategoryGroupHidden(group.id, hidden: $0)
                    },
                    onRename: { editCategoryGroup(group.id) },
                    onDelete: { requestDeleteCategoryGroup(group.id) },
                    onApplyTemplate: groupTemplateAction(.apply, for: group),
                    onOverwriteTemplate: groupTemplateAction(.overwrite, for: group),
                    totals: budgetStore.showGroupTotals ? group.totals : nil,
                    showsSpent: budgetStore.showCompactSpentColumn,
                    showsBudgeted: budgetStore.showBudgetedAmounts,
                    onToggleCollapse: { toggleCollapsed(group.id) },
                    isConnectedToSummary: docked == group.id && budgetStore.showCompactBudgetOverview,
                    dockID: group.id,
                    dockTracker: dock
                )
            }
        }
    }

    /// The income group drawn at the bottom of the table, extracted from the
    /// `List` so the body stays within the compiler's type-check budget.
    @ViewBuilder
    private func incomeSection(_ budget: BudgetMonth) -> some View {
        let isCollapsed = collapsedGroups.contains(Self.incomeGroupCollapseID)
        let categories = displayedIncomeCategories(in: budget)
        let header = incomeHeader(categories)
        Section {
            if !isCollapsed {
                ForEach(categories) { income in
                    CompactIncomeCategoryRow(
                        income: income,
                        isHidden: income.hidden,
                        isDimmed: income.isEffectivelyHidden,
                        onSetHidden: {
                            setCategoryHidden(income.categoryId, hidden: $0)
                        },
                        isTrackingBudget: budget.isTrackingBudget,
                        showsSpent: budgetStore.showCompactSpentColumn,
                        showsBudgeted: budgetStore.showBudgetedAmounts,
                        onEditBudget: { editingBudgetAmount = EditBudgetAmountTarget(income: $0) },
                        onShowTransactions: showTransactions,
                        onDelete: { requestDeleteCategory(id: income.categoryId, name: income.categoryName, isIncome: true) }
                    )
                }
            }
        } header: {
            DockObserver(dock) { docked in
                CompactIncomeGroupHeader(
                    name: header.name,
                    isCollapsed: isCollapsed,
                    isHidden: header.isHidden,
                    onSetHidden: header.onSetHidden,
                    onRename: header.onRename,
                    totalBudgeted: budget.totalBudgetedIncome,
                    totalReceived: budget.totalIncome,
                    isTrackingBudget: budget.isTrackingBudget,
                    showsSpent: budgetStore.showCompactSpentColumn,
                    showsBudgeted: budgetStore.showBudgetedAmounts,
                    onToggleCollapse: {
                        toggleCollapsed(Self.incomeGroupCollapseID)
                    },
                    isConnectedToSummary: docked == Self.incomeGroupCollapseID && budgetStore.showCompactBudgetOverview,
                    dockID: Self.incomeGroupCollapseID,
                    dockTracker: dock
                )
            }
        }
    }

    /// The principal toolbar item opens the month-and-year picker.
    private var monthStepper: some View {
        MonthPicker(selectedMonth: $selectedMonth)
            .buttonStyle(.plain)
            .foregroundStyle(.primary)
            .tint(.primary)
            .fixedSize(horizontal: true, vertical: false)
            .accessibilityIdentifier("budget.monthStepper")
    }

    /// The screen's toolbar, extracted from `body` so the whole screen stays
    /// within the compiler's type-check budget.
    @ToolbarContentBuilder
    private var budgetToolbar: some ToolbarContent {
        ToolbarItem(placement: .principal) {
            monthStepper
        }
        // Reorder mode replaces the table, so its way out replaces the actions.
        if isReordering {
            ToolbarItem(placement: .confirmationAction) {
                Button("Done", action: toggleReordering)
                    .accessibilityIdentifier("budget.reorderDone")
            }
        } else {
            // One button on each side keeps the month centered at large text
            // sizes. Two at the end push it aside.
            if budgetStore.currentBudgetId != nil {
                ToolbarItem(placement: .topBarLeading) {
                    BudgetSwitchMenu(budgetToUnlock: $budgetToUnlock)
                        .tint(.primary)
                        .accessibilityIdentifier("budget.switchBudget")
                }
            }
            MoreToolbarMenu {
                BudgetMoreMenu(
                    canAddCategory: firstSelectableGroupId != nil,
                    monthNote: displayedMonthNote,
                    perform: perform
                )
            }
        }
    }

    /// Runs a menu action, asking first when it would replace amounts.
    private func perform(_ action: BudgetMenuAction) {
        if action.replacementTitle != nil, selectedMonthHasBudgetedAmounts {
            pendingReplacement = action
            confirmingReplacement = true
        } else {
            run(action)
        }
    }

    /// Until the selected month has loaded there is no telling, so ask.
    private var selectedMonthHasBudgetedAmounts: Bool {
        guard let budget = budgetStore.currentBudgetMonth, budget.month == selectedMonth else { return true }
        return budget.hasBudgetedAmounts
    }

    private func run(_ action: BudgetMenuAction) {
        switch action {
        case .newCategory: newBudgetItem = .category
        case .newGroup: newBudgetItem = .group
        case .reorder: toggleReordering()
        case .editMonthNote: editingMonthNote = true
        case .copyLastMonth: copyPreviousMonthBudget()
        case .setToZero: setBudgetsToZero()
        case .checkTemplates: runTemplates(.check)
        case .applyTemplates: runTemplates(.apply)
        case .overwriteWithTemplates: runTemplates(.overwrite)
        case .cleanUpMonth: runCleanup()
        case .expandAllGroups: expandAllGroups()
        case .collapseAllGroups: collapseAllGroups()
        case .showDisplayOptions: editingBudgetViewOptions = true
        }
    }

    private var displayedMonthNote: EntityNote {
        Self.monthNote(monthNote, loadedFor: monthNoteMonth, selectedMonth: selectedMonth)
    }

    /// The note to offer for `selectedMonth`. Until that month's own read
    /// lands, the previous month's text is still in state; offering it would
    /// seed the editor with it under the new month's id and a save would
    /// overwrite the new month's note. `.unsupported` hides the item instead.
    nonisolated static func monthNote(
        _ note: EntityNote,
        loadedFor loadedMonth: String?,
        selectedMonth: String
    ) -> EntityNote {
        loadedMonth == selectedMonth ? note : .unsupported
    }

    private func reloadMonthNote() async {
        let month = selectedMonth
        let budgetId = budgetStore.currentBudgetId
        let note = await budgetStore.fetchNote(id: EntityNote.monthNoteId(month))
        // A slower read for a month already swiped away, or for a file since
        // closed, mustn't overwrite the one now on screen.
        if month == selectedMonth, budgetId == budgetStore.currentBudgetId {
            monthNote = note
            monthNoteMonth = month
        }
    }

    private func copyPreviousMonthBudget() {
        guard !isRunningBudgetAction else { return }
        isRunningBudgetAction = true
        Task {
            do {
                try await budgetStore.copyPreviousMonthBudget(month: selectedMonth)
            } catch {
                templateResult = .init(
                    title: ReportStrings.text("Error", locale: locale, bundle: .main),
                    message: error.localizedDescription
                )
            }
            isRunningBudgetAction = false
        }
    }

    private func setBudgetsToZero() {
        guard !isRunningBudgetAction else { return }
        isRunningBudgetAction = true
        Task {
            do {
                try await budgetStore.setBudgetsToZero(month: selectedMonth)
            } catch {
                templateResult = .init(
                    title: ReportStrings.text("Error", locale: locale, bundle: .main),
                    message: error.localizedDescription
                )
            }
            isRunningBudgetAction = false
        }
    }

    /// Run the month's template action and surface the outcome — the web
    /// shows these as toast notifications; an alert is the iOS equivalent.
    /// Pass `category` to scope the run to one row (GH #495 context menu).
    private func runTemplates(
        _ action: BudgetStore.GoalTemplateAction,
        for category: CategoryBudget? = nil,
        inGroup groupCategoryIds: Set<String>? = nil
    ) {
        guard !isRunningBudgetAction else { return }
        isRunningBudgetAction = true
        Task {
            let outcome: BudgetStore.GoalTemplateOutcome = if let category {
                await budgetStore.runGoalTemplates(
                    month: category.month, action: action, categoryId: category.categoryId
                )
            } else if let groupCategoryIds {
                await budgetStore.runGoalTemplates(
                    month: selectedMonth, action: action, categoryIds: groupCategoryIds
                )
            } else {
                await budgetStore.runGoalTemplates(month: selectedMonth, action: action)
            }
            isRunningBudgetAction = false
            templateResult = Self.templateAlert(
                outcome,
                singleCategory: category != nil,
                locale: locale,
                bundle: .main
            )
        }
    }

    /// A group's template action, or nil when goal templates are off or the
    /// group is hidden (month runs skip hidden groups too).
    private func groupTemplateAction(
        _ action: BudgetStore.GoalTemplateAction,
        for group: CategoryGroupSection
    ) -> (() -> Void)? {
        guard budgetStore.goalTemplatesEnabled, !group.isHidden,
              let budget = budgetStore.currentBudgetMonth else { return nil }
        let ids = Self.groupTemplateCategoryIds(groupId: group.id, in: budget)
        return { runTemplates(action, inGroup: ids) }
    }

    /// Every category in the group, not just the rows the filters left on
    /// screen: a zero-available category dropped by "Hide Spent Categories"
    /// is exactly the one that needs its template. `runGoalTemplates` skips
    /// hidden categories itself, as upstream's group menu does.
    nonisolated static func groupTemplateCategoryIds(groupId: String, in budget: BudgetMonth) -> Set<String> {
        Set(budget.allCategoryBudgets.filter { $0.groupId == groupId }.map(\.categoryId))
    }

    /// The web's template-run toasts as one alert; shared by the month and
    /// single-category runs.
    nonisolated static func templateAlert(
        _ outcome: BudgetStore.GoalTemplateOutcome,
        singleCategory: Bool = false,
        locale: Locale,
        bundle: Bundle
    ) -> GoalTemplateResultAlert {
        switch outcome {
        case .applied(let count):
            .init(
                title: ReportStrings.text("Templates Applied", locale: locale, bundle: bundle),
                message: String(localized: "Successfully applied templates to \(count) categories.", bundle: bundle, locale: locale)
            )
        case .upToDate:
            singleCategory
                ? .init(
                    title: ReportStrings.text("Apply Budget Template", locale: locale, bundle: bundle),
                    message: ReportStrings.text("No templates to apply for this category.", locale: locale, bundle: bundle)
                )
                : .init(
                    title: ReportStrings.text("Templates Applied", locale: locale, bundle: bundle),
                    message: ReportStrings.text("All templates are up to date.", locale: locale, bundle: bundle)
                )
        case .checkPassed:
            .init(
                title: ReportStrings.text("Check Passed", locale: locale, bundle: bundle),
                message: ReportStrings.text("All templates passed the check.", locale: locale, bundle: bundle)
            )
        case .errors(let errors):
            .init(
                title: ReportStrings.text("Template Errors", locale: locale, bundle: bundle),
                message: errors.joined(separator: "\n\n")
            )
        case .failed(let message):
            .init(
                title: ReportStrings.text("Template Error", locale: locale, bundle: bundle),
                message: message
            )
        }
    }

    private func runCleanup() {
        guard !isRunningBudgetAction else { return }
        isRunningBudgetAction = true
        Task {
            let outcome = await budgetStore.runCleanup(month: selectedMonth)
            isRunningBudgetAction = false
            let message: String = switch outcome {
            case .completed(.applied):
                ReportStrings.text(
                    "End of month cleanup completed.", locale: locale, bundle: .main
                )
            case .completed(.upToDate):
                ReportStrings.text(
                    "End of month cleanup is up to date.", locale: locale, bundle: .main
                )
            case .completed(.warning(let warnings)):
                warnings.map(cleanupWarningMessage).joined(separator: "\n\n")
            case .failed(let error):
                error
            }
            templateResult = .init(
                title: ReportStrings.text("End of Month Cleanup", locale: locale, bundle: .main),
                message: message
            )
        }
    }

    private func cleanupWarningMessage(_ warning: CleanupEngine.Warning) -> String {
        switch warning {
        case .noAvailableFunds(let category):
            ReportStrings.format(
                "%@ does not have available funds.", category,
                locale: locale, bundle: .main
            )
        case .noMatchingSinks(let group):
            ReportStrings.format(
                "Cleanup pool \"%@\" has no matching sink categories.", group,
                locale: locale, bundle: .main
            )
        case .noGlobalFunds:
            ReportStrings.text(
                "No funds are available to reallocate.", locale: locale, bundle: .main
            )
        }
    }

    /// The pinned summary plus the scrolling budget table, shown once a
    /// budget month has loaded. Extracted from `body` so the whole screen
    /// stays within the compiler's type-check budget.
    private func loadedBudgetContent(_ budget: BudgetMonth) -> some View {
        let backdrop = Color(isCompact ? CompactBudgetCard.backdrop : .systemGroupedBackground)
        // The Compact backdrop is white in light mode, so surfaces that sit
        // directly on it take the card fill to stay visible.
        let headerFill = Color(isCompact ? CompactBudgetCard.fill : .secondarySystemGroupedBackground)
        return VStack(spacing: 0) {
            if budgetStore.showBudgetCheckInStrip {
                BudgetCheckInStrip(
                    budget: budget,
                    selection: $categoryFilter,
                    unselectedFill: headerFill
                )
                // Since GH #546 the strip is the top surface whenever it's
                // shown, so it carries the standardized top gutter (GH #542).
                .padding(.top, isCompact ? 0 : TopBoxLayout.verticalContentMargin)
                .padding(.bottom, 8)
            }

            // The strip filters categories, so it can't express uncategorized
            // transactions — and the check-in card it replaced held the only
            // in-app route to that list (otherwise reachable only from a
            // notification tap).
            if budgetStore.uncategorizedCount > 0 {
                NavigationLink {
                    UncategorizedTransactionsView()
                } label: {
                    HStack {
                        Label(
                            "\(budgetStore.uncategorizedCount) uncategorized",
                            systemImage: "questionmark.circle.fill"
                        )
                        Spacer(minLength: 8)
                        Image(systemName: "chevron.right")
                            .font(.footnote.weight(.semibold))
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.orange)
                    // Reads as a full-width row like the List section it used
                    // to live in (GH #29 / #305), not a stray line of text.
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(BudgetView.uncategorizedFill), in: uncategorizedShape)
                }
                .accessibilityIdentifier("budgetUncategorized")
                .transition(.opacity)
                // With the strip hidden, clean style makes the bar the top
                // surface, so it carries the standardized top gutter (GH #542);
                // the summary's own padding supplies the gap below it. Compact
                // rows stay edge-to-edge.
                .padding(.top, isCompact ? 0 : TopBoxLayout.verticalContentMargin)
                .padding(.horizontal, isCompact ? 0 : sideMargin)
                .padding(.bottom, isCompact ? 8 : 0)
            }

            // Keep the summary above the List so it stays pinned while the
            // table scrolls (GH #155).
            if isCompact
                ? budgetStore.showCompactBudgetOverview
                : budgetStore.showCleanBudgetOverview {
                Group {
                    switch budgetStore.budgetDisplayStyle {
                    case .clean:
                        CleanBudgetSummary(
                            budget: budget,
                            showsBudgeted: budgetStore.showBudgetedAmounts
                        )
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                        .background(
                            RoundedRectangle(cornerRadius: 24)
                                .fill(Color(.secondarySystemGroupedBackground))
                        )
                        .accessibilityElement(children: .contain)
                        .accessibilityIdentifier("budget.topBox")
                    case .compact:
                        DockObserver(dock) { docked in
                            CompactBudgetSummary(
                                budget: budget,
                                showsSpent: budgetStore.showCompactSpentColumn,
                                showsBudgeted: budgetStore.showBudgetedAmounts,
                                isHeaderDocked: docked != nil
                            )
                        }
                        // Headers compare their frames to this edge to tell
                        // when they touch the summary.
                        .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxY } action: {
                            dock.setSummaryBottom($0)
                        }
                    }
                }
                .padding(
                    .horizontal,
                    isCompact ? 0 : sideMargin
                )
                .padding(.vertical, isCompact ? 0 : TopBoxLayout.verticalContentMargin)
                .background(backdrop.ignoresSafeArea())
            } else if !isCompact, budget.toBudget != nil {
                // With the Clean overview hidden, what's left to budget stays
                // in view as a single filled row, as in Actua's plan view.
                ReadyToBudgetRow(budget: budget)
                    .padding(.horizontal, sideMargin)
                    .padding(.vertical, TopBoxLayout.verticalContentMargin)
                    .background(Color(.systemGroupedBackground).ignoresSafeArea())
            }

            budgetTable(budget)
                .gesture(
                    DragGesture(minimumDistance: 30)
                        .onEnded { value in
                            let dx = value.translation.width
                            let dy = value.translation.height
                            guard abs(dx) > abs(dy) * 1.5, abs(dx) > 60 else { return }
                            if dx > 0 {
                                selectedMonth = Self.shiftMonth(selectedMonth, by: -1)
                            } else {
                                selectedMonth = Self.shiftMonth(selectedMonth, by: 1)
                            }
                        }
                )
        }
        // The uncategorized bar comes and goes with a sync or the last
        // transaction categorized; unanimated, the table jumped under it.
        .animation(AppAnimation.appearance, value: budgetStore.uncategorizedCount > 0)
        // The budget table is a fixed grid of narrow amount columns;
        // stretched to iPad width it becomes a category name and its numbers
        // separated by a foot of nothing.
        .readableWidth(background: backdrop)
        .background(backdrop.ignoresSafeArea())
    }

    /// The scrolling budget table: a pinned-header ScrollView in Clean style
    /// and the plain List in Compact.
    @ViewBuilder
    private func budgetTable(_ budget: BudgetMonth) -> some View {
        if isReordering {
            CategoryReorderTable(
                groups: groupedCategories,
                onMove: { await persistMove($0) },
                onMoveGroup: { await persistGroupMove($0) }
            )
        } else {
            switch budgetStore.budgetDisplayStyle {
            case .clean:
                cleanTable(budget)
            case .compact:
                compactTable(budget)
            }
        }
    }

    private func compactTable(_ budget: BudgetMonth) -> some View {
        List {
            if categoryFilter != .all, groupedCategories.isEmpty {
                ContentUnavailableView {
                    Label("No Matching Categories", systemImage: "line.3.horizontal.decrease.circle")
                } description: {
                    Text("Try another category filter.")
                } actions: {
                    Button("Show All Categories") {
                        categoryFilter = .all
                    }
                }
            }

            ForEach(groupedCategories, id: \.id) { group in
                groupSection(group)
            }

            // Income group last, matching the bottom of the web UI's
            // budget table.
            if categoryFilter == .all, !displayedIncomeCategories(in: budget).isEmpty {
                incomeSection(budget)
            }
        }
        // Collapse state lives in @AppStorage, and a write to that lands
        // outside any withAnimation transaction — so the rows have to be
        // animated from here, off the stored value, rather than at the
        // call site.
        .animation(AppAnimation.disclosure, value: collapsedGroupsStorage)
        .listSectionSpacing(.custom(0))
        // Edge to edge: the rows sit flush against the summary and the sides.
        .contentMargins([.horizontal, .top], 0, for: .scrollContent)
        // Pull-to-refresh belongs to the table alone. Attached to the
        // container instead, SwiftUI also wires it to the check-in
        // strip's horizontal ScrollView, so dragging the chips down
        // fired a sync.
        .refreshable {
            await budgetStore.sync()
        }
        .listStyle(.plain)
        // Let short rows (group headers) sit below the stock 44 pt
        // minimum; tap targets stay fine because the whole row is the
        // button.
        .environment(\.defaultMinListRowHeight, 32)
    }

    /// Clean style: each group is a pinned header bar over one rounded card,
    /// so the headers stay under the summary while the table scrolls. A
    /// ScrollView rather than a List: grouped List headers don't pin, and a
    /// context menu can't attach to a List section header.
    private func cleanTable(_ budget: BudgetMonth) -> some View {
        ScrollView {
            LazyVStack(spacing: 0, pinnedViews: [.sectionHeaders]) {
                if categoryFilter != .all, groupedCategories.isEmpty {
                    ContentUnavailableView {
                        Label("No Matching Categories", systemImage: "line.3.horizontal.decrease.circle")
                    } description: {
                        Text("Try another category filter.")
                    } actions: {
                        Button("Show All Categories") {
                            categoryFilter = .all
                        }
                    }
                }

                ForEach(groupedCategories, id: \.id) { group in
                    cleanGroupSection(group)
                }

                // Income group last, matching the bottom of the web UI's
                // budget table.
                if categoryFilter == .all, !displayedIncomeCategories(in: budget).isEmpty {
                    cleanIncomeSection(budget)
                }
            }
            // Collapse state lives in @AppStorage, and a write to that lands
            // outside any withAnimation transaction, so animate off the
            // stored value.
            .animation(AppAnimation.disclosure, value: collapsedGroupsStorage)
        }
        // A little air under the last row once scrolling ends.
        .contentMargins(.bottom, 8, for: .scrollContent)
        // The cards pad themselves so the pinned group headers stay full width.
        .contentMargins(.horizontal, 0, for: .scrollContent)
        // Pull-to-refresh belongs to the table alone, not the check-in strip.
        .refreshable {
            await budgetStore.sync()
        }
    }

    @ViewBuilder
    private func cleanGroupSection(_ group: CategoryGroupSection) -> some View {
        let isCollapsed = collapsedGroups.contains(group.id)
        Section {
            if !isCollapsed {
                cleanCard(group.categories) { row in
                    let category = budgetStore.categoryForProgress(row)
                    CleanCategoryBudgetRow(
                        category: category,
                        isHidden: category.hidden,
                        isDimmed: category.isEffectivelyHidden,
                        onSetHidden: {
                            setCategoryHidden(category.categoryId, hidden: $0)
                        },
                        onShowDetails: { selectedCategory = $0 },
                        onEditBudget: { editingBudgetAmount = EditBudgetAmountTarget(category: $0) },
                        // Name shows all time, Spent shows
                        // the displayed month (GH #56).
                        onShowTransactions: showTransactions,
                        onMoveMoney: moveMoney,
                        onApplyTemplate: budgetStore.goalTemplatesEnabled
                            ? { runTemplates(.apply, for: $0) } : nil,
                        onRename: { beginRenaming($0) },
                        onDelete: { requestDeleteCategory(id: $0.categoryId, name: $0.categoryName, isIncome: false) }
                    )
                }
            }
        } header: {
            BudgetGroupHeader(
                name: group.name,
                isCollapsed: isCollapsed,
                isHidden: group.isHidden,
                onSetHidden: {
                    setCategoryGroupHidden(group.id, hidden: $0)
                },
                onRename: { editCategoryGroup(group.id) },
                onDelete: { requestDeleteCategoryGroup(group.id) },
                onApplyTemplate: groupTemplateAction(.apply, for: group),
                onOverwriteTemplate: groupTemplateAction(.overwrite, for: group),
                balanceTotal: group.totals.balance,
                onToggleCollapse: { toggleCollapsed(group.id) }
            )
        }
    }

    @ViewBuilder
    private func cleanIncomeSection(_ budget: BudgetMonth) -> some View {
        let isCollapsed = collapsedGroups.contains(Self.incomeGroupCollapseID)
        let categories = displayedIncomeCategories(in: budget)
        let header = incomeHeader(categories)
        Section {
            if !isCollapsed {
                cleanCard(categories) { income in
                    IncomeCategoryRow(
                        income: income,
                        isHidden: income.hidden,
                        isDimmed: income.isEffectivelyHidden,
                        onSetHidden: {
                            setCategoryHidden(income.categoryId, hidden: $0)
                        },
                        showsBudgeted: budget.toBudget == nil && budgetStore.showBudgetedAmounts,
                        onEditBudget: { editingBudgetAmount = EditBudgetAmountTarget(income: $0) },
                        onShowTransactions: showTransactions,
                        onDelete: { requestDeleteCategory(id: income.categoryId, name: income.categoryName, isIncome: true) }
                    )
                }
            }
        } header: {
            BudgetGroupHeader(
                name: header.name,
                isCollapsed: isCollapsed,
                isHidden: header.isHidden,
                onSetHidden: header.onSetHidden,
                onRename: header.onRename,
                receivedTotal: budget.totalIncome,
                onToggleCollapse: {
                    toggleCollapsed(Self.incomeGroupCollapseID)
                }
            )
            .accessibilityIdentifier("budget.incomeGroupHeader")
        }
    }

    /// The income group's name and header actions, shared by both styles.
    /// The Income group can only be unhidden, never hidden: hiding it would
    /// drop the app's only income total from the table. Rename is safe, so
    /// it stays available. GH #130's collapse control still applies.
    private func incomeHeader(_ categories: [IncomeCategory]) -> (
        name: String,
        isHidden: Bool,
        onSetHidden: ((Bool) -> Void)?,
        onRename: (() -> Void)?
    ) {
        let group = budgetStore.categoryGroups.first(where: \.isIncome)
        let rawName = group?.name ?? categories.first?.groupName ?? "Income"
        return (
            rawName == "Income" ? ReportStrings.text("Income", locale: locale, bundle: .main) : rawName,
            group?.hidden == true,
            group.flatMap { group -> ((Bool) -> Void)? in
                group.hidden ? { setCategoryGroupHidden(group.id, hidden: $0) } : nil
            },
            group.map { group in { editingCategoryGroup = group } }
        )
    }

    /// One group's rows in a rounded card with inset dividers, matching the
    /// inset-grouped look the List used to draw.
    private func cleanCard<Item: Identifiable>(
        _ items: [Item],
        @ViewBuilder row: @escaping (Item) -> some View
    ) -> some View {
        VStack(spacing: 0) {
            ForEach(items) { item in
                row(item)
                if item.id != items.last?.id {
                    Divider().padding(.horizontal, 20)
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .padding(.horizontal, sideMargin)
        .padding(.bottom, 4)
    }

    /// Open the move-money sheet for a tapped balance (GH #128): cover
    /// overspending when red, move the surplus when green. The month is
    /// captured alongside so the picker lists its sibling categories.
    private func moveMoney(_ category: CategoryBudget) {
        guard let budget = budgetStore.currentBudgetMonth else { return }
        transferContext = BudgetTransferContext(category: category, budget: budget)
    }

    /// The group a new category starts out filed under: the first one the
    /// table would draw. Nil when the budget has no group to file it in.
    private var firstSelectableGroupId: String? {
        let visible = budgetStore.categoryGroups.filter { !$0.hidden }
        return visible.min { $0.sortOrder < $1.sortOrder }?.id
    }

    private func displayedIncomeCategories(in budget: BudgetMonth) -> [IncomeCategory] {
        Self.displayedIncomeCategories(
            in: budget,
            showHidden: budgetStore.showHiddenCategories,
            hideIncomeGroup: budgetStore.hideIncomeGroup
        )
    }

    /// The income rows to draw. Empty when the user hides the Income group,
    /// which also drops it from the section list and Expand/Collapse All.
    nonisolated static func displayedIncomeCategories(
        in budget: BudgetMonth,
        showHidden: Bool,
        hideIncomeGroup: Bool
    ) -> [IncomeCategory] {
        guard !hideIncomeGroup else { return [] }
        return showHidden ? budget.allIncomeCategories : budget.incomeCategories
    }

    private func beginRenaming(_ category: CategoryBudget) {
        renameText = category.categoryName
        renamingCategory = category
    }

    nonisolated static func renameName(_ draft: String) -> String? {
        let name = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : name
    }

    private func commitRename() {
        guard let category = renamingCategory,
              let name = Self.renameName(renameText),
              name != category.categoryName else { return }
        Task {
            do {
                try await budgetStore.renameCategory(
                    id: category.categoryId,
                    name: name,
                    month: category.month
                )
            } catch {
                budgetStore.error = error.localizedDescription
            }
        }
    }

    /// Entering reorder mode shows every group's categories, so a filter that
    /// hides some is cleared first.
    private func toggleReordering() {
        if !isReordering {
            categoryFilter = .all
        }
        withAnimation(.easeInOut(duration: 0.2)) {
            isReordering.toggle()
        }
    }

    /// Writes a drop (or a VoiceOver step) the way upstream's `category/move`
    /// does, and shows the new order once it is saved.
    private func persistMove(_ move: CategoryMove) async {
        do {
            try await budgetStore.moveCategory(
                id: move.id,
                toGroup: move.groupId,
                before: move.before,
                month: selectedMonth
            )
        } catch {
            budgetStore.error = error.localizedDescription
        }
    }

    private func persistGroupMove(_ move: CategoryGroupMove) async {
        do {
            try await budgetStore.moveCategoryGroup(id: move.id, before: move.before, month: selectedMonth)
        } catch {
            budgetStore.error = error.localizedDescription
        }
    }

    private func setCategoryHidden(_ id: String, hidden: Bool) {
        Task {
            do {
                try await budgetStore.setCategoryHidden(
                    id: id,
                    hidden: hidden,
                    month: selectedMonth
                )
            } catch {
                budgetStore.error = error.localizedDescription
            }
        }
    }

    private func editCategoryGroup(_ id: String) {
        editingCategoryGroup = budgetStore.categoryGroups.first { $0.id == id }
    }

    private func requestDeleteCategory(id: String, name: String, isIncome: Bool) {
        Task {
            // A failed preflight must not allow existing history or balances to
            // be deleted without a destination.
            let requiresTransfer = await (try? budgetStore.categoryRequiresTransfer(id: id)) ?? true
            pendingCategoryDeletion = CategoryDeletionRequest(
                id: id,
                name: name,
                categoryIds: [id],
                isIncome: isIncome,
                kind: .category,
                month: selectedMonth,
                requiresTransfer: requiresTransfer
            )
        }
    }

    private func requestDeleteCategoryGroup(_ id: String) {
        Task {
            guard let group = budgetStore.categoryGroups.first(where: { $0.id == id }) else { return }
            let requiresTransfer = await (try? budgetStore.categoryGroupRequiresTransfer(id: id)) ?? true
            pendingCategoryDeletion = CategoryDeletionRequest(
                id: group.id,
                name: group.name,
                categoryIds: group.categories.map(\.id),
                isIncome: group.isIncome,
                kind: .group,
                month: selectedMonth,
                requiresTransfer: requiresTransfer
            )
        }
    }

    private func setCategoryGroupHidden(_ id: String, hidden: Bool) {
        Task {
            do {
                try await budgetStore.setCategoryGroupHidden(
                    id: id,
                    hidden: hidden,
                    month: selectedMonth
                )
            } catch {
                budgetStore.error = error.localizedDescription
            }
        }
    }

    /// Push the category's transactions: month narrows to one "yyyy-MM",
    /// nil means all time (GH #56).
    private func showTransactions(_ category: CategoryBudget, month: String?) {
        transactionsDestination = CategoryTransactionsDestination(
            categoryId: category.categoryId,
            categoryName: category.categoryName,
            month: month
        )
    }

    private func showTransactions(_ income: IncomeCategory, month: String?) {
        transactionsDestination = CategoryTransactionsDestination(
            categoryId: income.categoryId,
            categoryName: income.categoryName,
            month: month
        )
    }

    struct CategoryGroupSection {
        let id: String
        let name: String
        let isHidden: Bool
        /// The rows to draw, after "Hide Spent Categories" filtering.
        let categories: [CategoryBudget]
        /// Totals over the group's non-hidden category list.
        let totals: CategoryGroupTotals
    }

    var groupedCategories: [CategoryGroupSection] {
        guard let budget = budgetStore.currentBudgetMonth else { return [] }
        let categories = budgetStore.showHiddenCategories
            ? budget.allCategoryBudgets
            : budget.categoryBudgets
        let byGroup = Dictionary(grouping: categories, by: { $0.groupId })
        var sections = byGroup
            .compactMap { groupId, items -> (Double, CategoryGroupSection)? in
                guard let first = items.first else { return nil }
                // An explicit filter is its own visibility rule: "Not Funded"
                // must still match zero-available categories even when the
                // Hide Spent Categories setting would drop them from "All".
                // Reordering needs every visible category, including spent rows,
                // without changing the user's normal-table visibility setting.
                let base = isReordering || categoryFilter == .all
                    ? budgetStore.visibleCategoryBudgets(items, includeSpent: isReordering)
                    : items.filter(categoryFilter.includes)
                let visible = base
                    .sorted { $0.categorySortOrder < $1.categorySortOrder }
                // A group whose rows are all hidden drops out entirely rather
                // than leaving a header stranded over an empty card.
                guard !visible.isEmpty else { return nil }
                return (
                    first.groupSortOrder,
                    CategoryGroupSection(
                        id: groupId,
                        name: first.groupName,
                        isHidden: first.groupHidden,
                        categories: visible,
                        totals: CategoryGroupTotals(
                            (isReordering || categoryFilter == .all ? items : visible)
                                .filter { !$0.isEffectivelyHidden }
                        )
                    )
                )
            }
        // A group you just made has no categories, so the month's rows above
        // can't know about it. Draw it anyway — otherwise creating a group
        // looks like it did nothing (GH #284). Income groups stay out: this
        // list is the expense table, and income has its own section below,
        // which likewise only appears once it has categories.
        // Empty placeholders only belong in the unfiltered table: a filter
        // that matches nothing should show the empty state, not bare headers.
        sections += budgetStore.categoryGroups
            .filter {
                (isReordering || categoryFilter == .all) && !$0.isIncome
                    && (budgetStore.showHiddenCategories || !$0.hidden)
                    && $0.categories.isEmpty
            }
            .map { group -> (Double, CategoryGroupSection) in
                (
                    group.sortOrder,
                    CategoryGroupSection(
                        id: group.id,
                        name: group.name,
                        isHidden: group.hidden,
                        categories: [],
                        totals: CategoryGroupTotals([])
                    )
                )
            }

        return sections
            .sorted { $0.0 < $1.0 }
            .map(\.1)
    }

    static func currentMonthString() -> String {
        yearMonthFormatter.string(from: Date())
    }

    static func shiftMonth(_ month: String, by offset: Int) -> String {
        BudgetStore.shiftBudgetMonth(month, by: offset) ?? month
    }
}

/// A name that always occupies two lines' height, so short and wrapping
/// names produce equal-height rows and the amount columns line up (GH
/// #252). A hidden copy reserves the space and the visible copy centers
/// within it — `reservesSpace` alone pins the text to the top.
private struct TwoLineName: View {
    let text: String
    let font: Font
    var minimumScaleFactor: CGFloat = 1

    var body: some View {
        ZStack {
            Text(text)
                .font(font)
                .lineLimit(2, reservesSpace: true)
                .minimumScaleFactor(minimumScaleFactor)
                .hidden()

            Text(text)
                .font(font)
                .lineLimit(2)
                .minimumScaleFactor(minimumScaleFactor)
        }
    }
}

/// Status filters stay visible above the category list, so checking the
/// month never requires opening a menu or scrolling past a large card.
struct BudgetCheckInStrip: View {
    let budget: BudgetMonth
    @Binding var selection: BudgetCategoryFilter
    let unselectedFill: Color
    @Environment(\.locale) private var locale

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(BudgetCategoryFilter.allCases) { filter in
                    Button {
                        selection = filter
                    } label: {
                        Text(filter.title(
                            count: count(for: filter),
                            isTrackingBudget: budget.isTrackingBudget,
                            locale: locale
                        ))
                        .filterChip(isSelected: selection == filter, unselectedFill: unselectedFill)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(ReportStrings.format("Show %@ categories", filter.title(
                        count: count(for: filter),
                        isTrackingBudget: budget.isTrackingBudget,
                        locale: locale
                    ), locale: locale, bundle: .main))
                    .accessibilityIdentifier("budgetFilter-\(filter.rawValue)")
                    .accessibilityAddTraits(selection == filter ? .isSelected : [])
                }
            }
        }
        .scrollIndicators(.hidden)
    }

    private func count(for filter: BudgetCategoryFilter) -> Int {
        budget.categoryBudgets.count(where: filter.includes)
    }
}

extension BudgetCategoryFilter {
    func title(
        count: Int,
        isTrackingBudget: Bool,
        locale: Locale = .autoupdatingCurrent,
        bundle: Bundle = .main
    ) -> String {
        let key = switch self {
        case .all: String.LocalizationValue("budget.filter.all \(count)")
        case .overspent where isTrackingBudget: String.LocalizationValue("budget.filter.overBudget \(count)")
        case .overspent: String.LocalizationValue("budget.filter.overspent \(count)")
        case .unassigned where isTrackingBudget: String.LocalizationValue("budget.filter.noBudget \(count)")
        case .unassigned: String.LocalizationValue("budget.filter.notFunded \(count)")
        case .approachingLimit where isTrackingBudget: String.LocalizationValue("budget.filter.nearBudget \(count)")
        case .approachingLimit: String.LocalizationValue("budget.filter.almostSpent \(count)")
        case .onTrack where isTrackingBudget: String.LocalizationValue("budget.filter.withinBudget \(count)")
        case .onTrack: String.LocalizationValue("budget.filter.onTrack \(count)")
        }
        return String(localized: LocalizedStringResource(key, locale: locale, bundle: bundle))
    }
}

/// Clean-style category row, matching the App Store screenshots: name and a
/// large Available amount up top, the progress bar beneath, then tappable
/// Budgeted/Spent captions.
struct CleanCategoryBudgetRow: View {
    @EnvironmentObject var budgetStore: BudgetStore
    @Environment(\.locale) private var locale
    let category: CategoryBudget
    var isHidden = false
    var isDimmed = false
    var onSetHidden: ((Bool) -> Void)?
    var onShowDetails: (CategoryBudget) -> Void = { _ in }
    var onEditBudget: (CategoryBudget) -> Void = { _ in }
    /// Push the category's transactions: month narrows to one "yyyy-MM",
    /// nil means all time (GH #56).
    var onShowTransactions: (CategoryBudget, String?) -> Void = { _, _ in }
    /// Open the move-money sheet for this category's balance (GH #128).
    var onMoveMoney: (CategoryBudget) -> Void = { _ in }
    /// Apply this category's own templates (GH #495); nil hides the item —
    /// callers gate it on the goalTemplatesEnabled flag.
    var onApplyTemplate: ((CategoryBudget) -> Void)?
    let onRename: (CategoryBudget) -> Void
    var onDelete: ((CategoryBudget) -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Button {
                    onShowDetails(category)
                } label: {
                    HStack(spacing: 6) {
                        if budgetStore.showCategoryStatusDots {
                            CompactCategoryStatusDot(state: category.statusState)
                        }
                        CategoryIcon(id: category.categoryId)
                        Text(category.categoryName)
                            .font(.body)
                            .lineLimit(2)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(BudgetCategoryAccessibility.details(category: category.categoryName, locale: locale))
                Spacer()
                // A zero balance has nothing to move and nothing to cover, so
                // it stays a plain label.
                Button {
                    onMoveMoney(category)
                } label: {
                    HStack(spacing: 4) {
                        GoalIcon(category: category)
                        Text(budgetStore.displayBalance(category.available))
                    }
                    .fontWeight(budgetStore.showBalancePills ? .semibold : .regular)
                    .foregroundColor(balanceTint)
                    .lineLimit(1)
                    .balancePill(
                        balanceTint,
                        isMasked: budgetStore.hideBalances,
                        active: budgetStore.showBalancePills
                    )
                }
                // The figure keeps its width and the name gives way: a
                // balance growing a digit must not break onto two lines.
                .layoutPriority(1)
                .buttonStyle(.borderless)
                .disabled(category.available == 0)
                .accessibilityLabel(BudgetCategoryAccessibility.balanceAction(
                    category: category.categoryName,
                    isOverspent: category.isOverspent,
                    locale: locale
                ))
                .rolloverIndicator(category.carryoverEnabled, color: balanceTint)
            }
            if budgetStore.showBudgetProgressBars,
               category.showsProgressBar(hiding: budgetStore.hiddenBudgetProgressCategoryIDs) {
                CategoryProgressBar(category: category)
            }
            HStack {
                if budgetStore.showBudgetedAmounts {
                    Button {
                        onEditBudget(category)
                    } label: {
                        HStack(spacing: 4) {
                            Text("Budgeted: \(budgetStore.displayBalance(category.budgeted))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Image(systemName: "pencil")
                                .font(.caption2)
                                .foregroundStyle(.tint)
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(BudgetCategoryAccessibility.editBudget(category: category.categoryName, locale: locale))
                }
                Spacer()
                Button {
                    onShowTransactions(category, category.month)
                } label: {
                    HStack(spacing: 4) {
                        // Green + signed so a deposit-only category doesn't
                        // read as spending (GH #102).
                        Text("Spent: \(budgetStore.displaySpentCaption(category.spent))")
                            .font(.caption)
                            .foregroundStyle(amountSignalColor(
                                .green,
                                when: category.spent > 0,
                                otherwise: .secondary,
                                isMasked: budgetStore.hideBalances
                            ))
                        Image(systemName: "list.bullet")
                            .font(.caption2)
                            .foregroundStyle(.tint)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(BudgetCategoryAccessibility.monthTransactions(
                    category: category.categoryName,
                    month: MonthPicker.title(for: category.month, locale: locale),
                    locale: locale
                ))
            }
        }
        .opacity(isDimmed ? 0.5 : 1)
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        // Padding, fill and hit shape sit inside the menu's view so the whole
        // row (not just the name) opens it and the lifted preview is the
        // full card row, not bare text.
        .background(Color(.secondarySystemGroupedBackground))
        .contentShape(Rectangle())
        .modifier(CategoryRowContextMenu(
            category: category,
            isHidden: isHidden,
            onSetHidden: onSetHidden,
            onShowDetails: onShowDetails,
            onEditBudget: onEditBudget,
            onShowTransactions: onShowTransactions,
            onMoveMoney: onMoveMoney,
            onApplyTemplate: onApplyTemplate,
            onRename: onRename,
            onDelete: onDelete
        ))
    }

    private var balanceTint: Color {
        budgetStore.categoryBalanceColor(for: category)
    }
}

/// Shared long-press/right-click menu for all category row styles — the same
/// actions as the row's tappable cells plus hide/show. Nothing here is a swipe
/// action: a row swipe would swallow the table's month navigation (GH #425).
struct CategoryRowContextMenu: ViewModifier {
    @EnvironmentObject private var budgetStore: BudgetStore
    @Environment(\.locale) private var locale
    let category: CategoryBudget
    let isHidden: Bool
    let onSetHidden: ((Bool) -> Void)?
    let onShowDetails: (CategoryBudget) -> Void
    let onEditBudget: (CategoryBudget) -> Void
    let onShowTransactions: (CategoryBudget, String?) -> Void
    let onMoveMoney: (CategoryBudget) -> Void
    let onApplyTemplate: ((CategoryBudget) -> Void)?
    let onRename: (CategoryBudget) -> Void
    var onDelete: ((CategoryBudget) -> Void)?

    func body(content: Content) -> some View {
        content.contextMenu {
            Button { onShowDetails(category) } label: {
                Label("Category Details", systemImage: "info.circle")
            }
            Button { onRename(category) } label: {
                Label("Rename Category", systemImage: "pencil")
            }
            .accessibilityIdentifier("categoryRename.action")
            PickCategoryIconButton(id: category.categoryId)
            Button { onEditBudget(category) } label: {
                Label("Edit Budgeted Amount", systemImage: "pencil")
            }
            if let onApplyTemplate {
                Button { onApplyTemplate(category) } label: {
                    Label("Apply Budget Template", systemImage: "wand.and.stars")
                }
            }
            Button { onShowTransactions(category, category.month) } label: {
                Label("Transactions This Month", systemImage: "list.bullet")
            }
            Button { onShowTransactions(category, nil) } label: {
                Label("All Transactions", systemImage: "list.bullet.rectangle")
            }
            // Zero balance: nothing to move, nothing to cover — same rule as
            // the balance pill.
            if category.available != 0 {
                Button { onMoveMoney(category) } label: {
                    Label(BudgetCategoryAccessibility.contextMoveAction(isOverspent: category.isOverspent, locale: locale),
                          systemImage: "arrow.left.arrow.right")
                }
            }
            if let onSetHidden {
                Button { onSetHidden(!isHidden) } label: {
                    Label(BudgetCategoryAccessibility.contextVisibility(isHidden: isHidden, locale: locale),
                          systemImage: isHidden ? "eye" : "eye.slash")
                }
            }
            // Offered with Budget Progress Bars off too: the widgets' bars,
            // which have their own switch, follow it.
            if category.showsProgressBar {
                let isProgressBarHidden = budgetStore.hiddenBudgetProgressCategoryIDs.contains(category.categoryId)
                Button {
                    budgetStore.setBudgetProgressBarHidden(!isProgressBarHidden, for: category.categoryId)
                } label: {
                    Label(
                        BudgetCategoryAccessibility.progressBarVisibility(isHidden: isProgressBarHidden, locale: locale),
                        systemImage: isProgressBarHidden ? "plus.rectangle" : "minus.rectangle"
                    )
                }
            }
            if let onDelete {
                Button(role: .destructive) { onDelete(category) } label: {
                    Label("Delete Category", systemImage: "trash")
                }
                .accessibilityIdentifier("categoryDelete.action")
            }
        }
    }
}

/// The balance pill's color, as Actua draws it: the status color (the user's
/// pick or its default) of the target's progress with goal templates on, else
/// of the row's own state. Exactly zero stays gray unless a goal is still in
/// progress. A masked amount stays neutral, so with Hide Balances on the
/// Available amount and its rollover arrow don't give the balance away. The
/// rest of the row (the status dot and progress bar) still shows the status,
/// which GH #913 left open: it shows a status rather than an amount.
func balanceColor(
    _ category: CategoryBudget,
    goalsEnabled: Bool,
    isMasked: Bool,
    statusColor: (CategoryProgressState) -> Color
) -> Color {
    let tone = balanceTone(category, goalsEnabled: goalsEnabled)
    if isMasked { return .primary }
    switch tone {
    case .muted: return .secondary
    case .overspent: return statusColor(.overspent)
    case .warning: return statusColor(.goalInProgress)
    case .overfunded: return statusColor(.goalOverfunded)
    case .positive: return statusColor(goalsEnabled ? category.balancePillState : category.progressState)
    }
}

extension BudgetStore {
    func categoryBalanceColor(for category: CategoryBudget) -> Color {
        balanceColor(
            category, goalsEnabled: goalTemplatesEnabled, isMasked: hideBalances,
            statusColor: categoryStatusDotColor(for:)
        )
    }
}

/// What the balance shows, as a tone rather than a color, so the widgets
/// can be sent the same answer and follow the Budget tab.
func balanceTone(_ category: CategoryBudget, goalsEnabled: Bool) -> CategoryBalanceTone {
    if category.isOverspent {
        return .overspent
    }
    switch goalsEnabled ? category.balancePillState : category.progressState {
    case .goalInProgress: return .warning
    case .goalOverfunded: return .overfunded
    // A funded goal stays green at zero, as on the web (GH #909).
    case .goalReached: return .positive
    default: return CategoryBalanceTone(available: category.available)
    }
}

/// To Budget and the tracking budget's Saved / Projected: red below zero,
/// green otherwise. Neutral with Hide Balances on, so the color can't give
/// away the sign the mask hides (GH #913).
func budgetResultColor(_ amount: Int, isMasked: Bool) -> Color {
    if isMasked {
        return .primary
    }
    return amount < 0 ? .red : .green
}

/// Whether To Budget is labelled "Overbudgeted": below zero, unless balances
/// are hidden, where the label must not give the sign away either (GH #913).
func showsOverbudgeted(_ toBudget: Int, isMasked: Bool) -> Bool {
    toBudget < 0 && !isMasked
}

/// `signal` where the color tells something about an amount (red below zero,
/// gray at zero, green for an inflow), `neutral` otherwise. Always `neutral`
/// with Hide Balances on, so the color can't give away what the mask hides
/// (GH #913).
func amountSignalColor(_ signal: Color, when signals: Bool, otherwise neutral: Color, isMasked: Bool) -> Color {
    signals && !isMasked ? signal : neutral
}

extension View {
    /// The web's CarryoverIndicator: a small arrow just past the balance's
    /// trailing edge, in the balance's color, when the category's overspending
    /// rolls into next month (GH #372). An overlay rather than a sibling so
    /// amounts stay column-aligned whether or not a row rolls over.
    func rolloverIndicator(_ shown: Bool, color: Color) -> some View {
        overlay(alignment: .trailing) {
            if shown {
                Image(systemName: "arrow.right")
                    .font(.system(size: 7, weight: .heavy))
                    .foregroundStyle(color)
                    .offset(x: 10)
                    .accessibilityHidden(true)
            }
        }
        .accessibilityHint(shown ? "Overspending rolls over to next month" : "")
    }
}

/// Whether `month` ("YYYY-MM") is before the current calendar month. The
/// strings are zero-padded, so a plain lexicographic compare is exact.
@MainActor private func isPastMonth(_ month: String) -> Bool {
    month < BudgetView.currentMonthString()
}

/// The tracking-budget result figure for the summary bar: actual savings once
/// a month is finished, projected savings while it's still current or ahead.
/// Mirrors the Actual webapp, which flips "Projected savings" to "Saved" when
/// the month rolls over.
@MainActor private func trackingSavings(
    _ budget: BudgetMonth,
    excluding excluded: Set<String>
) -> Int {
    isPastMonth(budget.month) ? budget.savedActual(excluding: excluded) : budget.projectedSavings
}

@MainActor private func trackingSavingsLabel(_ budget: BudgetMonth) -> String {
    isPastMonth(budget.month) ? "Saved" : "Projected"
}

/// Clean-style summary card: a 2x2 grid whose reading order follows the
/// money — came in, allocated, went out, left over. Two rows because four
/// currency amounts don't fit across narrow devices.
struct CleanBudgetSummary: View {
    @EnvironmentObject var budgetStore: BudgetStore
    let budget: BudgetMonth
    let showsBudgeted: Bool

    var body: some View {
        VStack(spacing: 12) {
            HStack(alignment: .top) {
                SummaryStat(
                    label: "Income",
                    value: budgetStore.displayBalance(budget.totalIncome)
                )
                Spacer()
                // GH #562: Income stands alone when Budgeted is hidden, so
                // no row ever carries more than two amounts.
                if showsBudgeted {
                    SummaryStat(
                        label: "Budgeted",
                        value: budgetStore.displayBalance(budget.totalBudgeted),
                        alignment: .trailing
                    )
                }
            }
            HStack(alignment: .top) {
                SummaryStat(
                    label: "Spent",
                    value: budgetStore.displayBalance(-budget.totalSpent(excluding: budgetStore.excludedFromSpentCategoryIds))
                )
                Spacer()
                // Envelope budgets lead with unallocated funds; tracking
                // budgets report savings instead — actual for a finished month,
                // projected for the current/future month.
                if let toBudget = budget.toBudget {
                    SummaryStat(
                        label: "To Budget",
                        value: budgetStore.displayBalance(toBudget),
                        budget: budget,
                        valueColor: budgetResultColor(toBudget, isMasked: budgetStore.hideBalances),
                        alignment: .trailing
                    )
                } else {
                    let value = trackingSavings(
                        budget,
                        excluding: budgetStore.excludedFromSpentCategoryIds
                    )
                    SummaryStat(
                        label: trackingSavingsLabel(budget),
                        value: budgetStore.displayBalance(value),
                        valueColor: budgetResultColor(value, isMasked: budgetStore.hideBalances),
                        alignment: .trailing
                    )
                }
            }
        }
        .padding(.vertical, 4)
    }
}

/// What's left to budget as one card matching the summary card, shown in
/// Clean style when the overview is hidden. Tapping it opens the budget
/// summary, like the To Budget figure in the card.
struct ReadyToBudgetRow: View {
    @EnvironmentObject private var budgetStore: BudgetStore
    @Environment(\.locale) private var locale
    @State private var showingSummary = false

    let budget: BudgetMonth

    var body: some View {
        let amount = budget.toBudget ?? 0
        let label = showsOverbudgeted(amount, isMasked: budgetStore.hideBalances)
            ? String(localized: "Overbudgeted", locale: locale)
            : String(localized: "Ready to Budget", locale: locale)
        let value = budgetStore.displayBalance(amount)
        Button {
            showingSummary = true
        } label: {
            HStack(spacing: 8) {
                Text(label)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Spacer(minLength: 8)
                Text(value)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(budgetResultColor(amount, isMasked: budgetStore.hideBalances))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .animatedAmount(value)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 18)
            .frame(maxWidth: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 24)
                    .fill(Color(.secondarySystemGroupedBackground))
            )
            .contentShape(RoundedRectangle(cornerRadius: 24))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("\(label), \(value)"))
        .accessibilityHint(Text(String(localized: "Budget Summary", locale: locale)))
        .accessibilityIdentifier("budget.readyToBudget")
        .fullScreenCover(isPresented: $showingSummary) {
            BudgetSummarySheet(month: budget.month)
        }
    }
}

/// The leading figure in the summary bar (To Budget / Income).
struct SummaryStat: View {
    @EnvironmentObject private var budgetStore: BudgetStore
    @Environment(\.locale) private var locale
    @State private var showingSummary = false

    let label: String
    let value: String
    var budget: BudgetMonth?
    var valueColor: Color = .primary
    var alignment: HorizontalAlignment = .leading

    private var displayedLabel: String {
        guard let toBudget = budget?.toBudget else { return label }
        return showsOverbudgeted(toBudget, isMasked: budgetStore.hideBalances)
            ? String(localized: "Overbudgeted", locale: locale)
            : String(localized: "To Budget", locale: locale)
    }

    var body: some View {
        VStack(alignment: alignment) {
            Text(displayedLabel)
                .font(.caption)
                .foregroundStyle(.secondary)
            if budget?.toBudget != nil {
                Button {
                    showingSummary = true
                } label: {
                    Text(value)
                        .font(.headline)
                        .foregroundColor(valueColor)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .animatedAmount(value)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(
                    Text("\(displayedLabel), \(value)")
                )
                .accessibilityHint(Text(String(localized: "Budget Summary", locale: locale)))
                .accessibilityIdentifier("budgetToBudgetAction")
            } else {
                Text(value)
                    .font(.headline)
                    .foregroundColor(valueColor)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .animatedAmount(value)
            }
        }
        .fullScreenCover(isPresented: $showingSummary) {
            if let budget {
                BudgetSummarySheet(month: budget.month)
            }
        }
    }
}

/// Clean section header: tap collapses, long-press opens the group's actions.
struct BudgetGroupHeader: View {
    @EnvironmentObject var budgetStore: BudgetStore
    @Environment(\.locale) private var locale
    let name: String
    let isCollapsed: Bool
    var isHidden = false
    var onSetHidden: ((Bool) -> Void)?
    var onRename: (() -> Void)?
    var onDelete: (() -> Void)?
    var onApplyTemplate: (() -> Void)?
    var onOverwriteTemplate: (() -> Void)?
    /// Income groups show the money received beside their name.
    var receivedTotal: Int?
    /// Expense groups show the sum of their categories' balances.
    var balanceTotal: Int?
    let onToggleCollapse: () -> Void
    var body: some View {
        // Tap collapses; long-press opens the actions, like a category row.
        // (A List section header can't present a context menu, which is why
        // the Clean table is a ScrollView with pinned headers.)
        Button(action: onToggleCollapse) {
            headerContent
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityHint(ReportStrings.text("Toggles the group's categories", locale: locale, bundle: .main))
        // A pinned, opaque bar: rows scroll cleanly beneath it, and it is tall
        // enough to read as a divider. The bar (not just the label) is the
        // menu's view, so the long-press highlight spans the full row.
        .padding(.horizontal, 24)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity)
        .background(Color(.systemGroupedBackground))
        .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 14, style: .continuous))
        .contentShape(Rectangle())
        .contextMenu {
            actions
        }
        .opacity(isHidden ? 0.5 : 1)
    }

    private var headerContent: some View {
        HStack(spacing: 4) {
            DisclosureChevron(
                isExpanded: !isCollapsed,
                font: .caption2.weight(.semibold)
            )
            .foregroundStyle(.secondary)
            Text(name)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
                .lineLimit(2)
                .minimumScaleFactor(0.85)
            Spacer(minLength: 4)
            if let receivedTotal {
                Text("Received \(budgetStore.displayBalance(receivedTotal))")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            } else if let balanceTotal {
                Text(budgetStore.displayBalance(balanceTotal))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(amountSignalColor(.red, when: balanceTotal < 0, otherwise: .secondary, isMasked: budgetStore.hideBalances))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
        }
        .contentShape(Rectangle())
    }

    private var actions: some View {
        let items = ContextMenuHostAction.groupActions(
            isHidden: isHidden,
            onApplyTemplate: onApplyTemplate,
            onOverwriteTemplate: onOverwriteTemplate,
            onRename: onRename,
            onSetHidden: onSetHidden,
            onDelete: onDelete,
            locale: locale
        )
        return ForEach(items.indices, id: \.self) { index in
            Button(role: items[index].isDestructive ? .destructive : nil, action: items[index].handler) {
                Label(items[index].title, systemImage: items[index].systemImage)
            }
        }
    }

    private var accessibilityLabel: String {
        let state = isCollapsed
            ? ReportStrings.text("collapsed", locale: locale, bundle: .main)
            : ReportStrings.text("expanded", locale: locale, bundle: .main)
        if let receivedTotal {
            return ReportStrings.format("%@, %@, received %@", name, state, budgetStore.displayBalance(receivedTotal), locale: locale, bundle: .main)
        }
        if let balanceTotal {
            return ReportStrings.format("%@, %@, balance %@", name, state, budgetStore.displayBalance(balanceTotal), locale: locale, bundle: .main)
        }
        return ReportStrings.format("%@, %@", name, state, locale: locale, bundle: .main)
    }
}

/// One income category: name and the amount received this month. Tracking
/// budgets can budget income, so they also get a "Budgeted" caption.
struct IncomeCategoryRow: View {
    @EnvironmentObject var budgetStore: BudgetStore
    @Environment(\.locale) private var locale
    let income: IncomeCategory
    var isHidden = false
    var isDimmed = false
    var onSetHidden: ((Bool) -> Void)?
    var showsBudgeted = false
    var onEditBudget: (IncomeCategory) -> Void = { _ in }
    var onShowTransactions: (IncomeCategory, String?) -> Void = { _, _ in }
    var onDelete: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Button {
                    onShowTransactions(income, nil)
                } label: {
                    HStack(spacing: 6) {
                        CategoryIcon(id: income.categoryId)
                        TwoLineName(
                            text: income.categoryName,
                            font: .body,
                            minimumScaleFactor: 0.85
                        )
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(ReportStrings.format("All transactions for %@", income.categoryName, locale: locale, bundle: .main))

                Spacer()

                Button { onShowTransactions(income, income.month) } label: {
                    Text(budgetStore.displayBalance(income.received))
                        .foregroundColor(amountSignalColor(.green, when: income.received > 0, otherwise: .secondary, isMasked: budgetStore.hideBalances))
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(BudgetCategoryAccessibility.monthTransactions(
                    category: income.categoryName,
                    month: MonthPicker.title(for: income.month, locale: locale),
                    locale: locale
                ))
            }
            if showsBudgeted {
                Button {
                    onEditBudget(income)
                } label: {
                    HStack(spacing: 4) {
                        Text("Budgeted: \(budgetStore.displayBalance(income.budgeted))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Image(systemName: "pencil")
                            .font(.caption2)
                            .foregroundStyle(.tint)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(CompactBudgetAccessibility.editBudget(
                    category: income.categoryName,
                    amount: budgetStore.displayBalance(income.budgeted),
                    locale: locale
                ))
                .accessibilityIdentifier("incomeBudgeted.\(income.categoryId)")
            }
        }
        .opacity(isDimmed ? 0.5 : 1)
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(Color(.secondarySystemGroupedBackground))
        .contentShape(Rectangle())
        // Hide/show lives in the context menu, not a swipe action: a row
        // swipe swallows the table's horizontal month navigation (GH #425),
        // and Compact's income row already works this way.
        .contextMenu {
            PickCategoryIconButton(id: income.categoryId)
            if let onSetHidden {
                Button {
                    onSetHidden(!isHidden)
                } label: {
                    Label(BudgetCategoryAccessibility.visibility(isHidden: isHidden, locale: locale), systemImage: isHidden ? "eye" : "eye.slash")
                }
            }
            if let onDelete {
                Button(role: .destructive, action: onDelete) {
                    Label("Delete Category", systemImage: "trash")
                }
                .accessibilityIdentifier("categoryDelete.action")
            }
        }
    }
}

/// A compact category editor. Amount cells in the budget table keep their
/// existing actions; tapping the name is reserved for the category's own
/// metadata and quick-assignment shortcuts.
struct CategoryBudgetDetailSheet: View {
    @EnvironmentObject var budgetStore: BudgetStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    let category: CategoryBudget

    @State private var name: String
    @State private var editingNote = false
    @State private var note: EntityNote = .unsupported
    @State private var history: [CategoryBudget] = []
    @State private var rolloverEnabled: Bool
    @State private var isSavingName = false
    @State private var isSavingRollover = false
    @State private var isApplyingSuggestion = false
    @State private var isApplyingTemplate = false
    @State private var editingAutomations = false
    @State private var errorMessage: String?

    init(category: CategoryBudget) {
        self.category = category
        _name = State(initialValue: category.categoryName)
        _rolloverEnabled = State(initialValue: category.carryoverEnabled)
    }

    private var isTracking: Bool {
        budgetStore.currentBudgetMonth?.isTrackingBudget == true
    }

    private var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var quickAssignSuggestions: [QuickAssignSuggestion] {
        category.quickAssignSuggestions(history: history)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Name") {
                    TextField("Category Name", text: $name)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.words)
                        .accessibilityIdentifier("categoryEditor.name")
                }

                if note.supported {
                    Section("Note") {
                        Button {
                            editingNote = true
                        } label: {
                            if note.isEmpty {
                                Label("Add Note", systemImage: "note.text.badge.plus")
                            } else {
                                Text(NoteLinkText.attributed(note.text))
                                    .foregroundStyle(.primary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                        .accessibilityIdentifier("categoryEditor.note")
                    }
                }

                if budgetStore.goalTemplatesEnabled {
                    goalSection
                }

                Section {
                    // The binding, not onChange, kicks off the write: a failed
                    // save reverts the state directly, which must not re-save.
                    // The guard covers a second tap landing before .disabled
                    // re-renders, so two writes can't race for the same rows.
                    Toggle("Rollover Overspending", isOn: Binding(
                        get: { rolloverEnabled },
                        set: { enabled in
                            guard !isSavingRollover else { return }
                            isSavingRollover = true
                            rolloverEnabled = enabled
                            Task { await saveRollover(enabled) }
                        }
                    ))
                    .disabled(isSavingRollover)
                    .accessibilityIdentifier("categoryEditor.rollover")
                } footer: {
                    Text(isTracking
                        ? ReportStrings.format("Carry this category's balance into next month. Applies from %@ onward.", MonthPicker.title(for: category.month, locale: locale), locale: locale, bundle: .main)
                        : ReportStrings.format("Carry overspending into next month instead of taking it from To Budget. Applies from %@ onward.", MonthPicker.title(for: category.month, locale: locale), locale: locale, bundle: .main))
                }

                Section(
                    content: {
                        // A suggestion overwrites this month's amount, so name the
                        // month and show what's there now — otherwise the user
                        // confirms a budget write blind.
                        LabeledContent(MonthPicker.title(for: category.month, locale: locale)) {
                            Text(budgetStore.displayBalance(category.budgeted))
                                .monospacedDigit()
                        }
                        .accessibilityIdentifier("categoryEditor.currentAmount")

                        if quickAssignSuggestions.isEmpty {
                            Text("No suggestions available")
                                .foregroundStyle(.secondary)
                        } else {
                            ForEach(quickAssignSuggestions) { suggestion in
                                Button {
                                    Task { await apply(suggestion) }
                                } label: {
                                    HStack {
                                        Text(Self.quickAssignTitle(
                                            for: suggestion.kind,
                                            isTracking: isTracking,
                                            historyCount: history.count,
                                            locale: locale,
                                            bundle: .main
                                        ))
                                        .foregroundStyle(.tint)
                                        Spacer(minLength: 12)
                                        Text(budgetStore.displayBalance(suggestion.amount))
                                            .foregroundStyle(.primary)
                                            .monospacedDigit()
                                            .fixedSize(horizontal: true, vertical: false)
                                    }
                                }
                                .buttonStyle(.plain)
                                .disabled(isApplyingSuggestion)
                                .accessibilityIdentifier("categoryEditor.quickAssign.\(suggestion.kind.rawValue)")
                            }
                        }
                    },
                    header: {
                        Text(ReportStrings.text(isTracking ? "Quick Budget" : "Quick Assign", locale: locale, bundle: .main))
                            .accessibilityIdentifier("categoryEditor.quickAssignHeader")
                    },
                    footer: {
                        Text("Suggestions use this category's existing Actual history and replace the amount shown above.")
                    }
                )

                Section {
                    Toggle("Include in Spent", isOn: Binding(
                        get: { budgetStore.isCategoryIncludedInSpent(category.categoryId) },
                        set: { budgetStore.setCategoryIncludedInSpent($0, categoryId: category.categoryId) }
                    ))
                    .accessibilityIdentifier("categoryEditor.includeInSpent")
                } footer: {
                    Text("Excluded categories stay in the budget and transaction totals, but are left out of Spent, Saved, and Net on the Budget and Accounts tabs.")
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("Edit Category")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        Task { await saveName() }
                    }
                    .disabled(isSavingName || trimmedName.isEmpty)
                }
            }
            // The note and the history load after the sheet is up; their
            // rows ease in instead of knocking the sections below them down.
            .animation(AppAnimation.appearance, value: note.supported)
            .animation(AppAnimation.appearance, value: history.count)
            .task { await reloadSupportingDetails() }
            .sheet(isPresented: $editingNote, onDismiss: {
                Task { note = await budgetStore.fetchNote(id: category.categoryId) }
            }) {
                NoteEditorView(
                    noteId: category.categoryId,
                    title: trimmedName.isEmpty ? category.categoryName : trimmedName,
                    note: note.text
                )
            }
            .sheet(isPresented: $editingAutomations) {
                BudgetAutomationsSheet(categoryId: category.categoryId, month: category.month)
            }
            .disabled(isSavingName)
            .interactiveDismissDisabled(isSavingName)
        }
    }

    /// Goal status mirroring the web's balance tooltip: funding state against
    /// the goal, the goal type (long-term `#goal` vs template automation), and
    /// the tracked amount. Templates are set in the category note (`#template`
    /// / `#goal` lines) and applied from the month's template actions.
    private var goalSection: some View {
        Section(
            content: {
                if let goal = category.goal, let difference = category.differenceToGoal {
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
                    LabeledContent(ReportStrings.text("Goal Type", locale: locale, bundle: .main), value: ReportStrings.text(category.longGoal ? "Goal" : "Automation", locale: locale, bundle: .main))
                    LabeledContent(ReportStrings.text("Goal", locale: locale, bundle: .main)) {
                        Text(budgetStore.displayBalance(goal)).monospacedDigit()
                    }
                    LabeledContent(ReportStrings.text(category.longGoal ? "Balance" : "Budgeted", locale: locale, bundle: .main)) {
                        Text(budgetStore.displayBalance(category.goalTrackedAmount))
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
                if category.goal == nil, !budgetStore.goalTemplatesUIEnabled {
                    Text("Define templates with #template or #goal lines in this category's note, then apply them here.")
                }
            }
        )
    }

    private func applyTemplate() async {
        isApplyingTemplate = true
        errorMessage = nil
        let outcome = await budgetStore.runGoalTemplates(
            month: category.month, action: .apply, categoryId: category.categoryId
        )
        switch outcome {
        case .applied:
            dismiss()
        case .upToDate:
            errorMessage = ReportStrings.text("No templates to apply for this category.", locale: locale, bundle: .main)
            isApplyingTemplate = false
        case .errors(let errors):
            errorMessage = errors.joined(separator: "\n")
            isApplyingTemplate = false
        case .failed(let message):
            errorMessage = message
            isApplyingTemplate = false
        case .checkPassed:
            isApplyingTemplate = false
        }
    }

    private func reloadSupportingDetails() async {
        async let fetchedNote = budgetStore.fetchNote(id: category.categoryId)
        async let fetchedHistory = budgetStore.budgetHistory(for: category)
        note = await fetchedNote
        history = await fetchedHistory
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

    private func apply(_ suggestion: QuickAssignSuggestion) async {
        isApplyingSuggestion = true
        errorMessage = nil
        do {
            try await budgetStore.setBudgetAmount(
                month: category.month,
                categoryId: category.categoryId,
                amountCents: suggestion.amount
            )
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
            isApplyingSuggestion = false
        }
    }

    /// Writes immediately, like the web's balance menu — a rollover change
    /// is a budget edit, not part of the name draft the Save button commits.
    private func saveRollover(_ enabled: Bool) async {
        errorMessage = nil
        do {
            try await budgetStore.setBudgetCarryover(
                month: category.month,
                categoryId: category.categoryId,
                enabled: enabled
            )
        } catch {
            errorMessage = error.localizedDescription
            rolloverEnabled = !enabled
        }
        isSavingRollover = false
    }

    private func saveName() async {
        guard trimmedName != category.categoryName else {
            dismiss()
            return
        }
        isSavingName = true
        errorMessage = nil
        do {
            try await budgetStore.renameCategory(
                id: category.categoryId,
                name: trimmedName,
                month: category.month
            )
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
            isSavingName = false
        }
    }
}

/// One place for the mode-neutral wording (the status color, `tint`, lives
/// with the type in ActualiShared), shared by the bar, the dot, and the
/// detail sheet — so VoiceOver says the same thing for the same category
/// everywhere. The detail sheet keeps its own envelope/tracking titles on
/// top of this.
extension CategoryProgressState {
    var statusText: String {
        statusText(locale: .autoupdatingCurrent)
    }

    func statusText(locale: Locale, bundle: Bundle = .main) -> String {
        switch self {
        case .overspent: ReportStrings.text("budget.status.overspent", locale: locale, bundle: bundle)
        case .spent: ReportStrings.text("budget.status.fullySpent", locale: locale, bundle: bundle)
        case .spending: ReportStrings.text("budget.status.partiallySpent", locale: locale, bundle: bundle)
        case .funded: ReportStrings.text("budget.status.funded", locale: locale, bundle: bundle)
        case .unassigned: ReportStrings.text("budget.status.noMoneyAssigned", locale: locale, bundle: bundle)
        case .goalInProgress: ReportStrings.text("budget.status.goalInProgress", locale: locale, bundle: bundle)
        case .goalReached: ReportStrings.text("budget.status.goalReached", locale: locale, bundle: bundle)
        case .goalOverfunded: ReportStrings.text("budget.status.goalOverfunded", locale: locale, bundle: bundle)
        }
    }
}

extension CategoryBudget {
    /// What VoiceOver reads for the row's progress bar. The widgets read
    /// the same words, which the app writes into their snapshot.
    func progressAccessibilityLabel(locale: Locale) -> String {
        if usesGoalProgress {
            return ReportStrings.format(
                "%@, %lld percent of goal",
                statusState.statusText(locale: locale),
                Int64((progressFraction(inverted: false) * 100).rounded()),
                locale: locale
            )
        }
        return ReportStrings.format(
            "%@, spent %lld percent of available",
            progressState.statusText(locale: locale),
            Int64((progressFraction * 100).rounded()),
            locale: locale
        )
    }
}

/// Spent-vs-available bar for a budget row. Fill and color mirror the row's
/// Available amount: green while money remains, red once overspent. Inverse
/// mode draws the remaining share instead, so it starts full and drains.
struct CategoryProgressBar: View {
    @EnvironmentObject private var budgetStore: BudgetStore
    @Environment(\.locale) private var locale
    let category: CategoryBudget

    private var fraction: Double {
        category.progressFraction(inverted: budgetStore.showInverseBudgetProgressBars)
    }

    private var statusColor: Color {
        budgetStore.categoryStatusDotColor(for: category.statusState)
    }

    private var trackTint: Color {
        category.statusState.trackColor(status: statusColor, inverted: budgetStore.showInverseBudgetProgressBars)
    }

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(trackTint)
                Capsule()
                    .fill(statusColor)
                    .frame(width: geometry.size.width * fraction)
            }
        }
        .frame(height: 5)
        // Budgeting a category moves its bar as the money lands (shrinks it,
        // or fills it in inverse mode), so the edit is visible in the row
        // itself and not only in the pill.
        .animation(AppAnimation.amount, value: fraction)
        .accessibilityElement()
        .accessibilityLabel(category.progressAccessibilityLabel(locale: locale))
    }
}

/// A deliberately quiet status cue for budget rows. The category detail sheet
/// carries the full plain-language status so the main budget remains scannable.
struct CompactCategoryStatusDot: View {
    @EnvironmentObject private var budgetStore: BudgetStore
    @Environment(\.locale) private var locale
    let state: CategoryProgressState

    var body: some View {
        Circle()
            .fill(budgetStore.categoryStatusDotColor(for: state))
            .frame(width: 7, height: 7)
            .accessibilityLabel(state.statusText(locale: locale, bundle: .main))
            .accessibilityIdentifier("categoryStatusDot")
    }
}

/// Shared fields needed to edit a category-month's budget, whether income or expense.
private struct EditBudgetAmountTarget: Identifiable {
    let month: String
    let categoryId: String
    let categoryName: String
    let budgeted: Int

    var id: String {
        "\(month)-\(categoryId)"
    }

    init(category: CategoryBudget) {
        month = category.month
        categoryId = category.categoryId
        categoryName = category.categoryName
        budgeted = category.budgeted
    }

    init(income: IncomeCategory) {
        month = income.month
        categoryId = income.categoryId
        categoryName = income.categoryName
        budgeted = income.budgeted
    }
}

/// Edit the budgeted amount for one category-month. Saving writes through
/// the sync engine (optimistic local-first) and refreshes the month.
private struct EditBudgetAmountSheet: View {
    @EnvironmentObject var budgetStore: BudgetStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    let target: EditBudgetAmountTarget

    @State private var amountText: String
    @State private var errorMessage: String?
    @State private var isSaving = false

    init(target: EditBudgetAmountTarget) {
        self.target = target
        let initial = target.budgeted == 0
            ? ""
            : String(format: "%.2f", Double(target.budgeted) / 100.0)
        _amountText = State(initialValue: initial)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    AmountInputField(
                        text: $amountText,
                        conventionalAmountEntry: budgetStore.conventionalAmountEntry,
                        allowsNegative: true,
                        autofocus: true
                    )
                } header: {
                    Text(ReportStrings.format("Budgeted in %@", MonthPicker.title(for: target.month, locale: locale), locale: locale, bundle: .main))
                } footer: {
                    if let errorMessage {
                        Text(errorMessage)
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle(target.categoryName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                        .disabled(isSaving)
                }
            }
        }
        .presentationDetents([.medium])
        .interactiveDismissDisabled(isSaving)
    }

    private func save() {
        isSaving = true
        errorMessage = nil
        Task {
            do {
                // An emptied field means "no longer budgeted", i.e. zero.
                let cents = try BudgetStore.budgetAmountCents(
                    from: amountText.isEmpty ? "0" : amountText,
                    allowNegative: true
                )
                try await budgetStore.setBudgetAmount(
                    month: target.month,
                    categoryId: target.categoryId,
                    amountCents: cents
                )
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
                isSaving = false
            }
        }
    }
}

struct MonthPicker: View {
    @Binding var selectedMonth: String
    @Environment(\.locale) private var locale
    @State private var isShowingMonthGrid = false
    @State private var displayedYear = Calendar.current.component(.year, from: Date())

    var body: some View {
        Button {
            displayedYear = Self.year(fromMonth: selectedMonth)
            isShowingMonthGrid = true
        } label: {
            HStack(spacing: 6) {
                Text(Self.shortTitle(for: selectedMonth, locale: locale))
                    .font(.headline)
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.caption.weight(.semibold))
            }
            .contentShape(.rect)
        }
        // Keep the month fully spoken even though the toolbar uses an abbreviation.
        .accessibilityLabel(Self.title(for: selectedMonth, locale: locale))
        .accessibilityHint("Choose a month")
        .popover(isPresented: $isShowingMonthGrid, arrowEdge: .top) {
            monthGrid
                .presentationCompactAdaptation(.popover)
        }
    }

    private var monthGrid: some View {
        VStack(spacing: 14) {
            HStack {
                Button {
                    displayedYear -= 1
                } label: {
                    Image(systemName: "chevron.left")
                        .frame(width: 40, height: 36)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Previous year")
                .accessibilityIdentifier("budget.monthPicker.previousYear")

                Spacer(minLength: 8)

                Text(String(displayedYear))
                    .font(.headline.monospacedDigit())
                    .accessibilityIdentifier("budget.monthPicker.year")

                Spacer(minLength: 8)

                Button {
                    displayedYear += 1
                } label: {
                    Image(systemName: "chevron.right")
                        .frame(width: 40, height: 36)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Next year")
                .accessibilityIdentifier("budget.monthPicker.nextYear")
            }

            LazyVGrid(
                columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4),
                spacing: 8
            ) {
                ForEach(1...12, id: \.self) { month in
                    let monthKey = Self.monthKey(year: displayedYear, month: month)
                    let isSelected = selectedMonth == monthKey

                    Button {
                        selectedMonth = monthKey
                        isShowingMonthGrid = false
                    } label: {
                        Text(Self.monthSymbol(year: displayedYear, month: month, locale: locale))
                            .font(.subheadline.weight(isSelected ? .semibold : .regular))
                            .foregroundStyle(isSelected ? Color.accentColor : Color.primary)
                            .frame(maxWidth: .infinity, minHeight: 40)
                            .background {
                                RoundedRectangle(cornerRadius: 8)
                                    .fill(isSelected ? Color.accentColor.opacity(0.16) : Color.clear)
                            }
                            .overlay {
                                RoundedRectangle(cornerRadius: 8)
                                    .strokeBorder(
                                        isSelected ? Color.accentColor.opacity(0.35) : Color.clear,
                                        lineWidth: 1
                                    )
                            }
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Self.title(for: monthKey, locale: locale))
                    .accessibilityIdentifier("budget.monthPicker.month.\(monthKey)")
                }
            }
        }
        .padding(16)
        .frame(width: 320)
    }

    nonisolated static func year(fromMonth month: String) -> Int {
        Int(month.split(separator: "-").first ?? "") ?? Calendar.current.component(.year, from: Date())
    }

    nonisolated static func monthKey(year: Int, month: Int) -> String {
        String(format: "%04d-%02d", year, month)
    }

    nonisolated static func monthSymbol(year: Int, month: Int, locale: Locale) -> String {
        guard let date = date(fromMonth: monthKey(year: year, month: month)) else {
            return monthKey(year: year, month: month)
        }
        return formatter(template: "MMM", locale: locale).string(from: date)
    }

    nonisolated static func title(for month: String, locale: Locale = .autoupdatingCurrent) -> String {
        guard let date = date(fromMonth: month) else {
            return month
        }
        return Self.formatter(template: "yMMMM", locale: locale).string(from: date)
    }

    /// `title(for:)` abbreviated to a fixed-ish width for the toolbar stepper.
    nonisolated static func shortTitle(for month: String, locale: Locale = .autoupdatingCurrent) -> String {
        guard let date = date(fromMonth: month) else {
            return month
        }
        return Self.formatter(template: "yMMM", locale: locale).string(from: date)
    }

    /// Cached per (template, locale): construction is slow and this runs per
    /// row per redraw.
    private nonisolated static let formatterCache = FormatterCache<DateFormatter>()

    private nonisolated static func formatter(template: String, locale: Locale) -> DateFormatter {
        formatterCache.value("MonthPicker|\(template)|\(locale.identifier)") {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: locale.identifier)
            formatter.calendar = Calendar(identifier: .gregorian)
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.dateFormat = DateFormatter.dateFormat(fromTemplate: template, options: 0, locale: locale) ?? template
            return formatter
        }
    }

    nonisolated static func date(fromMonth month: String) -> Date? {
        let parts = month.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 2,
              parts[0].count == 4,
              parts[1].count == 2,
              parts[0].allSatisfy(\.isNumber),
              parts[1].allSatisfy(\.isNumber),
              let year = Int(parts[0]),
              year > 0,
              let monthNumber = Int(parts[1]),
              (1...12).contains(monthNumber) else {
            return nil
        }
        var components = DateComponents()
        components.year = year
        components.month = monthNumber
        components.day = 1
        var calendar = Calendar(identifier: .gregorian)
        guard let utc = TimeZone(secondsFromGMT: 0) else { return nil }
        calendar.timeZone = utc
        return calendar.date(from: components)
    }
}

#Preview {
    BudgetView()
        .environmentObject(BudgetStore.previewInstance())
}
