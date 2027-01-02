import Combine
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
    /// The banner is a card on the grouped page, so it takes the card fill: in
    /// dark mode a plain background would vanish into the page.
    nonisolated static let uncategorizedFill = UIColor.secondarySystemGroupedBackground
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
    /// How far the header has folded up under the scroll.
    @State private var collapse = HeaderCollapse()
    @State private var transferContext: BudgetTransferContext?
    @State private var transactionsDestination: CategoryTransactionsDestination?
    @State private var newBudgetItem: NewBudgetItem?
    /// Which group headers have scrolled up under the top bar. Kept out of
    /// `@State`: a change there would rebuild the whole table on a scroll frame.
    @State private var sticky = StickyGroupTracker()
    @State private var stickyHeaderHeight: CGFloat = 44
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

    /// The order is the same in every month, so while reordering Clean has a
    /// title in the month's place, and leaves out the header about it.
    private var showsMonth: Bool {
        isCompact || !isReordering
    }

    /// Shape for the "N uncategorized" link's background, matching the shape
    /// used elsewhere for each display style. The compact style keeps sharp
    /// corners since its rows sit edge-to-edge with no rounding.
    private var uncategorizedShape: AnyShape {
        switch budgetStore.budgetDisplayStyle {
        case .clean: AnyShape(RoundedRectangle.card)
        case .compact: AnyShape(Rectangle())
        }
    }

    var body: some View {
        NavigationStack {
            Group {
                if let budget = budgetStore.currentBudgetMonth {
                    loadedBudgetContent(budget)
                        .modifier(CategoryIconPicker(budgetID: budgetStore.currentBudgetId))
                } else if !budgetStore.isLoading {
                    ContentUnavailableView(
                        "No Budget Loaded",
                        systemImage: "chart.pie",
                        description: Text(ReportStrings.text("Go to More → Connection & Data to connect to your Actual Budget server", locale: locale, bundle: .main))
                    )
                } else {
                    // Something for the page's gray to fill while it loads.
                    Color.clear
                }
            }
            .background(Color(.systemGroupedBackground))
            .quickAddButton()
            // Keep the toolbar a fixed height above the pinned summary.
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { budgetToolbar }
            .onAppear {
                selectedMonth = budgetStore.lastViewedBudgetMonth ?? budgetStore.currentMonthString()
            }
            .onChange(of: budgetStore.currentBudgetId) { _, _ in
                // The last file's note for the same month string isn't this
                // file's note.
                monthNoteMonth = nil
                selectedMonth = budgetStore.lastViewedBudgetMonth ?? budgetStore.currentMonthString()
            }
            // The switch or the start day changed which month today is in.
            .onChange(of: budgetStore.budgetMonths) { _, _ in
                selectedMonth = budgetStore.lastViewedBudgetMonth ?? budgetStore.currentMonthString()
            }
            .onChange(of: selectedMonth) { _, newMonth in
                // Landing on the current month is not a choice to remember: it
                // would keep the tab there after the next month starts.
                if budgetStore.lastViewedBudgetMonth != nil || newMonth != budgetStore.currentMonthString() {
                    budgetStore.lastViewedBudgetMonth = newMonth
                }
                Task {
                    await budgetStore.fetchBudgetMonth(newMonth)
                    // The inspector stays open across months; its amounts and
                    // actions must be the shown month's.
                    if newMonth == selectedMonth, let budget = budgetStore.currentBudgetMonth, budget.month == newMonth {
                        selectedCategory = Self.selection(selectedCategory, in: budget)
                    }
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
                    // .id resets the sheet's @State (history, note, rollover)
                    // when the selection moves to another category or month:
                    // unlike a sheet, the inspector stays mounted across them.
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

    /// One group's rows, extracted from the table so the body stays within
    /// the compiler's type-check budget.
    @ViewBuilder
    private func groupSection(_ group: CategoryGroupSection) -> some View {
        let isCollapsed = collapsedGroups.contains(group.id)
        compactSection(id: group.id, hidesHeader: group.id == groupedCategories.first?.id, rows: {
            if !isCollapsed {
                compactRows(group.categories, hasStatusDots: budgetStore.showCategoryStatusDots) { row in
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
                        showsProgressBars: budgetStore.showsProgressBar(for: category),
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
        }, pinnedHeader: {
            DockObserver(dock) { docked in
                compactGroupHeader(group, docked: docked, tracksDock: true)
            }
        }, rowHeader: {
            compactGroupHeader(group, docked: nil, tracksDock: false)
        })
    }

    private func compactGroupHeader(
        _ group: CategoryGroupSection,
        docked: String?,
        tracksDock: Bool
    ) -> some View {
        CompactBudgetGroupHeader(
            name: group.name,
            isCollapsed: collapsedGroups.contains(group.id),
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
            dockTracker: tracksDock ? dock : nil
        )
    }

    /// One Compact section. Before iOS 26 its header is the List's own pinned
    /// header, docking against the summary. On iOS 26 the current group's header
    /// lives in the top panel instead (`stickyCompactHeader`), and the header
    /// here is just the section's first row, scrolling with it.
    @ViewBuilder
    private func compactSection(
        id: String,
        hidesHeader: Bool,
        @ViewBuilder rows: () -> some View,
        @ViewBuilder pinnedHeader: () -> some View,
        @ViewBuilder rowHeader: () -> some View
    ) -> some View {
        if LiquidGlass.isAvailable {
            if !hidesHeader {
                rowHeader()
                    .modifier(tracksScrolledPast(id))
            }
            rows()
        } else {
            Section { rows() } header: { pinnedHeader() }
        }
    }

    /// One group's rows, with dividers that start past the status dots. Before
    /// iOS 26 the List draws them.
    private func compactRows<Item: Identifiable>(
        _ items: [Item],
        hasStatusDots: Bool = false,
        @ViewBuilder row: @escaping (Item) -> some View
    ) -> some View {
        ForEach(items) { item in
            row(item)
            if LiquidGlass.isAvailable, item.id != items.last?.id {
                Divider()
                    .padding(.leading, hasStatusDots ? 29 : 16)
                    .padding(.trailing, 16)
            }
        }
    }

    /// The income group drawn at the bottom of the table, extracted from the
    /// table so the body stays within the compiler's type-check budget.
    @ViewBuilder
    private func incomeSection(_ budget: BudgetMonth) -> some View {
        let isCollapsed = collapsedGroups.contains(Self.incomeGroupCollapseID)
        let categories = displayedIncomeCategories(in: budget)
        compactSection(id: Self.incomeGroupCollapseID, hidesHeader: groupedCategories.isEmpty, rows: {
            if !isCollapsed {
                compactRows(categories) { income in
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
        }, pinnedHeader: {
            DockObserver(dock) { docked in
                compactIncomeHeader(budget, docked: docked, tracksDock: true)
            }
        }, rowHeader: {
            compactIncomeHeader(budget, docked: nil, tracksDock: false)
        })
    }

    private func compactIncomeHeader(
        _ budget: BudgetMonth,
        docked: String?,
        tracksDock: Bool
    ) -> some View {
        let header = incomeHeader(displayedIncomeCategories(in: budget))
        return CompactIncomeGroupHeader(
            name: header.name,
            isCollapsed: collapsedGroups.contains(Self.incomeGroupCollapseID),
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
            dockTracker: tracksDock ? dock : nil
        )
    }

    /// The principal toolbar item: the month opens the month-and-year picker,
    /// and the arrows beside it go one month back or on.
    private var monthStepper: some View {
        HStack(spacing: 0) {
            monthArrow("Previous Month", systemImage: "chevron.left", offset: -1)
                .accessibilityIdentifier("budget.previousMonth")
            MonthPicker(
                selectedMonth: $selectedMonth,
                dates: budgetStore.budgetMonths.datesText(selectedMonth, locale: locale),
                showsChevron: false
            )
            .accessibilityIdentifier("budget.monthStepper")
            monthArrow("Next Month", systemImage: "chevron.right", offset: 1)
                .accessibilityIdentifier("budget.nextMonth")
        }
        .buttonStyle(.plain)
        .foregroundStyle(.primary)
        .tint(.primary)
    }

    private func monthArrow(_ label: LocalizedStringKey, systemImage: String, offset: Int) -> some View {
        Button {
            selectedMonth = Self.shiftMonth(selectedMonth, by: offset)
        } label: {
            Image(systemName: systemImage)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .frame(width: 44, height: 44)
                .contentShape(.rect)
        }
        .accessibilityLabel(label)
    }

    /// The screen's toolbar, extracted from `body` so the whole screen stays
    /// within the compiler's type-check budget.
    @ToolbarContentBuilder
    private var budgetToolbar: some ToolbarContent {
        ToolbarItem(placement: .principal) {
            if showsMonth {
                monthStepper
            } else {
                Text("Reorder")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
            }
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

    private var backdrop: Color {
        Color(.systemGroupedBackground)
    }

    /// The filters, the uncategorized row and the summary, above the table.
    /// They fold up with `collapse`, except Compact's summary, which is a single
    /// row already; without one they stay as they are.
    private func topPanel(_ budget: BudgetMonth, collapse: HeaderCollapse? = nil) -> some View {
        VStack(spacing: 0) {
            if budgetStore.showBudgetCheckInStrip {
                BudgetCheckInStrip(
                    budget: budget,
                    selection: $categoryFilter
                )
                // Since GH #546 the strip is the top surface whenever it's
                // shown, so it carries the standardized top gutter (GH #542).
                .padding(.top, isCompact ? 0 : TopBoxLayout.verticalContentMargin)
                .padding(.bottom, 8)
                // One in use stays: it decides what the table shows.
                .foldsAway(.filters, in: collapse, isEnabled: categoryFilter == .all)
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
                .foldsAway(.uncategorized, in: collapse)
            }

            // Keep the summary above the table so it stays pinned while that
            // scrolls (GH #155). Clean's folds down to its bottom row.
            if isCompact, LiquidGlass.isAvailable {
                if budgetStore.showCompactBudgetOverview {
                    CompactBudgetSummary(
                        budget: budget,
                        showsSpent: budgetStore.showCompactSpentColumn,
                        showsBudgeted: budgetStore.showBudgetedAmounts,
                        isHeaderDocked: !isReordering && !tableSectionIDs(budget).isEmpty
                    )
                }
            } else if isCompact
                ? budgetStore.showCompactBudgetOverview
                : budgetStore.showCleanBudgetOverview {
                Group {
                    switch budgetStore.budgetDisplayStyle {
                    case .clean:
                        CleanBudgetSummary(
                            budget: budget,
                            showsBudgeted: budgetStore.showBudgetedAmounts,
                            collapse: collapse
                        )
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                        .glassSurface(
                            in: .card,
                            fill: Color(.secondarySystemGroupedBackground)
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
                .background {
                    if isCompact {
                        backdrop.ignoresSafeArea()
                    }
                }
            } else if !isCompact, budget.toBudget != nil {
                // With the Clean overview hidden, what's left to budget stays
                // in view as a single filled row, as in Actua's plan view.
                ReadyToBudgetRow(budget: budget)
                    .padding(.horizontal, sideMargin)
                    .padding(.vertical, TopBoxLayout.verticalContentMargin)
            }
        }
    }

    /// Clean's summary is glass over the rows on iOS 26. A group name pinned
    /// under it would be bare text over them (GH #1040), and in the glass it
    /// comes apart from its own rows, so there it scrolls along with them.
    private var pinsGroupName: Bool {
        isCompact || !LiquidGlass.isAvailable
    }

    /// The pinned summary plus the scrolling budget table, shown once a
    /// budget month has loaded. Extracted from `body` so the whole screen
    /// stays within the compiler's type-check budget.
    private func loadedBudgetContent(_ budget: BudgetMonth) -> some View {
        let sectionIDs = tableSectionIDs(budget)
        let table = budgetTable(budget)
            .gesture(
                DragGesture(minimumDistance: 30)
                    .onEnded { value in
                        let dx = value.translation.width
                        let dy = value.translation.height
                        guard showsMonth, abs(dx) > abs(dy) * 1.5, abs(dx) > 60 else { return }
                        if dx > 0 {
                            selectedMonth = Self.shiftMonth(selectedMonth, by: -1)
                        } else {
                            selectedMonth = Self.shiftMonth(selectedMonth, by: 1)
                        }
                    }
            )
        return Group {
            // Before iOS 26 Compact keeps its docked-header layout.
            if isCompact, !LiquidGlass.isAvailable {
                VStack(spacing: 0) {
                    topPanel(budget)
                    table
                }
            } else {
                CollapsingHeader(
                    collapse: collapse,
                    background: backdrop,
                    // Only glass has use for the rows behind it: not reordering,
                    // or a tracking budget without its overview. Compact's two
                    // panels would mirror them where they meet.
                    fadesRows: !pinsGroupName && !isReordering
                        && (budgetStore.showCleanBudgetOverview || budget.toBudget != nil)
                ) { collapse in
                    // Reordering needs the room more than Clean's tall header.
                    // Compact's stays, and open: that list doesn't fold it.
                    if showsMonth {
                        topPanel(budget, collapse: isReordering ? nil : collapse)
                    }
                    if !isReordering, pinsGroupName {
                        if collapse != nil {
                            stickyHeader(budget)
                                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { stickyHeaderHeight = $0 }
                        } else if !sectionIDs.isEmpty {
                            // Drawn once: it reports where it is to `sticky`.
                            Color.clear.frame(height: stickyHeaderHeight)
                        }
                    }
                } table: {
                    table
                }
            }
        }
        .onChange(of: sectionIDs, initial: true) { _, ids in sticky.order = ids }
        // The uncategorized bar comes and goes with a sync or the last
        // transaction categorized; unanimated, the table jumped under it.
        .animation(AppAnimation.appearance, value: budgetStore.uncategorizedCount > 0)
        // The budget table is a fixed grid of narrow amount columns;
        // stretched to iPad width it becomes a category name and its numbers
        // separated by a foot of nothing.
        .readableWidth(background: backdrop)
        .background(backdrop.ignoresSafeArea())
    }

    /// The scrolling budget table: a ScrollView, or the plain List in Compact
    /// before iOS 26.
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

    /// The plain List before iOS 26, whose section headers pin themselves. After
    /// that a ScrollView: a List neither snaps the header open or closed nor
    /// knows how far it can scroll.
    @ViewBuilder
    private func compactTable(_ budget: BudgetMonth) -> some View {
        if LiquidGlass.isAvailable {
            foldingTable { compactSections(budget) }
        } else {
            List { compactSections(budget) }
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
                // The plain style's own backdrop is white; the page's gray shows instead.
                .scrollContentBackground(.hidden)
                // Let short rows (group headers) sit below the stock 44 pt
                // minimum; tap targets stay fine because the whole row is the
                // button.
                .environment(\.defaultMinListRowHeight, 32)
        }
    }

    /// What either table shows when the filter leaves no categories.
    @ViewBuilder
    private var noMatchingCategories: some View {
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
    }

    @ViewBuilder
    private func compactSections(_ budget: BudgetMonth) -> some View {
        noMatchingCategories

        ForEach(groupedCategories, id: \.id) { group in
            groupSection(group)
        }

        // Income group last, matching the bottom of the web UI's
        // budget table.
        if categoryFilter == .all, !displayedIncomeCategories(in: budget).isEmpty {
            incomeSection(budget)
        }
    }

    /// Clean style: each group is a header over one rounded card. Before iOS 26
    /// the header of the group at the top lives in the top bar
    /// (`stickyGroupHeader`), so rows scroll under it like they do under the
    /// summary. A ScrollView rather than a List: a context menu can't attach to
    /// a List section header.
    private func cleanTable(_ budget: BudgetMonth) -> some View {
        let sectionIDs = tableSectionIDs(budget)
        return foldingTable {
            noMatchingCategories

            ForEach(groupedCategories, id: \.id) { group in
                // A pinned first header is the bar's until it scrolls away.
                cleanGroupSection(group, showsHeader: !pinsGroupName || group.id != sectionIDs.first)
            }

            // Income group last, matching the bottom of the web UI's
            // budget table.
            if categoryFilter == .all, !displayedIncomeCategories(in: budget).isEmpty {
                cleanIncomeSection(budget, showsHeader: !pinsGroupName || Self.incomeGroupCollapseID != sectionIDs.first)
            }
        }
    }

    /// A budget table whose scrolling folds the header up.
    private func foldingTable(@ViewBuilder _ sections: () -> some View) -> some View {
        ScrollView {
            LazyVStack(spacing: 0, content: sections)
                // Collapse state lives in @AppStorage, and a write to that lands
                // outside any withAnimation transaction, so animate off the
                // stored value.
                .animation(AppAnimation.disclosure, value: collapsedGroupsStorage)
        }
        .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y + $0.contentInsets.top <= 1 } action: { _, atTop in
            // A header scrolled past without ever being laid out can't report
            // that it came back, so the top resets them all. A new table, for
            // another filter or after reordering, starts with this too.
            if atTop {
                sticky.reset()
            }
        }
        // A little air under the last row once scrolling ends.
        .contentMargins(.bottom, 8, for: .scrollContent)
        // The cards pad themselves so group headers stay full width.
        .contentMargins(.horizontal, 0, for: .scrollContent)
        // Pull-to-refresh belongs to the table alone, not the check-in strip.
        .refreshable {
            await budgetStore.sync()
        }
        .foldsHeader(collapse)
        // Another filter shows other rows, so it starts at the top, with the
        // header open again.
        .id(categoryFilter)
    }

    @ViewBuilder
    private func stickyHeader(_ budget: BudgetMonth) -> some View {
        if isCompact {
            stickyCompactHeader(budget)
        } else {
            stickyGroupHeader(budget)
        }
    }

    /// Always present while there are groups, so the panel's height never
    /// changes as the user scrolls and the table doesn't jump.
    @ViewBuilder
    private func stickyCompactHeader(_ budget: BudgetMonth) -> some View {
        // Captured once: the header is rebuilt on every step of a push.
        let groups = groupedCategories
        StickyGroupObserver(sticky, first: tableSectionIDs(budget).first) { id, isIncoming in
            if id == Self.incomeGroupCollapseID {
                compactIncomeHeader(budget, docked: isIncoming ? nil : id, tracksDock: false)
            } else if let group = groups.first(where: { $0.id == id }) {
                compactGroupHeader(group, docked: isIncoming ? nil : id, tracksDock: false)
            }
        }
    }

    /// Every section in table order, which is what the top bar steps through.
    private func tableSectionIDs(_ budget: BudgetMonth) -> [String] {
        groupedCategories.map(\.id)
            + (categoryFilter == .all && !displayedIncomeCategories(in: budget).isEmpty
                ? [Self.incomeGroupCollapseID] : [])
    }

    private func cleanGroupHeader(_ group: CategoryGroupSection) -> some View {
        BudgetGroupHeader(
            name: group.name,
            isCollapsed: collapsedGroups.contains(group.id),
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

    private func cleanIncomeHeader(_ budget: BudgetMonth) -> some View {
        let header = incomeHeader(displayedIncomeCategories(in: budget))
        return BudgetGroupHeader(
            name: header.name,
            isCollapsed: collapsedGroups.contains(Self.incomeGroupCollapseID),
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

    /// The header of the group at the top of the table, shown in the top bar.
    /// Always present while there are groups, so the table's inset never
    /// changes as the user scrolls.
    @ViewBuilder
    private func stickyGroupHeader(_ budget: BudgetMonth) -> some View {
        // Captured once: the header is rebuilt on every step of a push.
        let groups = groupedCategories
        StickyGroupObserver(sticky, first: tableSectionIDs(budget).first) { id, _ in
            if id == Self.incomeGroupCollapseID {
                cleanIncomeHeader(budget)
            } else if let group = groups.first(where: { $0.id == id }) {
                cleanGroupHeader(group)
            }
        }
    }

    /// Reports when a header reaches the top bar, from the table's rows.
    private func tracksScrolledPast(_ id: String) -> some ViewModifier {
        ScrolledPastTracker(id: id, tracker: sticky, isEnabled: pinsGroupName)
    }

    @ViewBuilder
    private func cleanGroupSection(_ group: CategoryGroupSection, showsHeader: Bool) -> some View {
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
            if showsHeader {
                cleanGroupHeader(group)
                    .modifier(tracksScrolledPast(group.id))
            }
        }
    }

    @ViewBuilder
    private func cleanIncomeSection(_ budget: BudgetMonth, showsHeader: Bool) -> some View {
        let isCollapsed = collapsedGroups.contains(Self.incomeGroupCollapseID)
        let categories = displayedIncomeCategories(in: budget)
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
            if showsHeader {
                cleanIncomeHeader(budget)
                    .modifier(tracksScrolledPast(Self.incomeGroupCollapseID))
            }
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
        .clipShape(.card)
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

    /// The same category in `budget`'s month; nil when it has no row there.
    nonisolated static func selection(_ selected: CategoryBudget?, in budget: BudgetMonth) -> CategoryBudget? {
        budget.allCategoryBudgets.first { $0.categoryId == selected?.categoryId }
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
    /// hides some is cleared first. Leaving it, the table starts at the top.
    private func toggleReordering() {
        if isReordering {
            collapse.scroll(to: 0, of: .infinity)
        } else {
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
                    : items.filter {
                        categoryFilter.includes($0, hidingDecimalPlaces: budgetStore.hideDecimalPlaces)
                    }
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

/// Status filters above the category list, so checking the month never
/// requires opening a menu or scrolling past a large card.
struct BudgetCheckInStrip: View {
    @EnvironmentObject private var budgetStore: BudgetStore
    let budget: BudgetMonth
    @Binding var selection: BudgetCategoryFilter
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
                        .filterChip(isSelected: selection == filter)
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
        // In Compact it touches the navigation bar, which drew a line there.
        .topScrollEdgeEffectHidden()
    }

    private func count(for filter: BudgetCategoryFilter) -> Int {
        budget.categoryBudgets.count {
            filter.includes($0, hidingDecimalPlaces: budgetStore.hideDecimalPlaces)
        }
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
                            CompactCategoryStatusDot(
                                state: category.statusState(hidingDecimalPlaces: budgetStore.hideDecimalPlaces)
                            )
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
            if budgetStore.showsProgressBar(for: category) {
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
                            .foregroundStyle(budgetStore.signedAmountColor(category.spent, when: category.spent > 0))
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
    hideDecimalPlaces: Bool = false,
    statusColor: (CategoryProgressState) -> Color
) -> Color {
    let tone = balanceTone(
        category,
        goalsEnabled: goalsEnabled,
        hideDecimalPlaces: hideDecimalPlaces
    )
    if isMasked {
        return .primary
    }
    switch tone {
    case .muted: return .secondary
    case .overspent: return statusColor(.overspent)
    case .warning: return statusColor(.goalInProgress)
    case .overfunded: return statusColor(.goalOverfunded)
    case .positive:
        let state = goalsEnabled
            ? category.balancePillState(hidingDecimalPlaces: hideDecimalPlaces)
            : category.progressState(hidingDecimalPlaces: hideDecimalPlaces)
        return statusColor(state)
    }
}

extension BudgetStore {
    func signedAmountColor(_ amount: Int, when visible: Bool, otherwise neutral: Color = .secondary) -> Color {
        visible && !hideBalances ? balanceColor(for: amount, accent: accent) : neutral
    }

    /// The amount as shown, so a total that reads "0" isn't colored by its hidden cents.
    func displayedCents(_ cents: Int) -> Int {
        hideDecimalPlaces ? CurrencyAmountFormat.roundedToWholeUnits(cents) : cents
    }

    func compactBalanceColor(_ amount: Int) -> Color {
        switch CompactBalanceTone(amount: displayedCents(amount), isMasked: hideBalances) {
        case .negative, .positive: balanceColor(for: amount, accent: accent)
        case .zero: .secondary
        case .masked: .primary
        }
    }

    func categoryBalanceColor(for category: CategoryBudget) -> Color {
        balanceColor(
            category, goalsEnabled: goalTemplatesEnabled, isMasked: hideBalances,
            hideDecimalPlaces: hideDecimalPlaces, statusColor: categoryStatusDotColor(for:)
        )
    }
}

/// What the balance shows, as a tone rather than a color, so the widgets
/// can be sent the same answer and follow the Budget tab.
func balanceTone(
    _ category: CategoryBudget,
    goalsEnabled: Bool,
    hideDecimalPlaces: Bool = false
) -> CategoryBalanceTone {
    let available = category.displayedAvailable(hidingDecimalPlaces: hideDecimalPlaces)
    let state = goalsEnabled
        ? category.balancePillState(hidingDecimalPlaces: hideDecimalPlaces)
        : category.progressState(hidingDecimalPlaces: hideDecimalPlaces)
    switch state {
    case .overspent: return .overspent
    case .goalInProgress: return .warning
    case .goalOverfunded: return .overfunded
    // A funded goal stays green at zero, as on the web (GH #909).
    case .goalReached: return .positive
    default: return CategoryBalanceTone(available: available)
    }
}

/// To Budget and the tracking budget's Saved / Projected: red below zero,
/// green otherwise. Neutral with Hide Balances on, so the color can't give
/// away the sign the mask hides (GH #913).
func budgetResultColor(_ amount: Int, isMasked: Bool, accent: CatppuccinAccent? = nil) -> Color {
    if isMasked {
        return .primary
    }
    if accent != nil {
        return CatppuccinAccent.balanceTint(negative: amount < 0)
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

/// The tracking-budget result figure for the summary bar: actual savings once
/// a month is finished, projected savings while it's still current or ahead.
/// Mirrors the Actual webapp, which flips "Projected savings" to "Saved" when
/// the month rolls over. Months ("YYYY-MM") are zero-padded, so a plain
/// lexicographic compare is exact.
private func trackingSavings(
    _ budget: BudgetMonth,
    currentMonth: String,
    excluding excluded: Set<String>
) -> Int {
    budget.month < currentMonth ? budget.savedActual(excluding: excluded) : budget.projectedSavings
}

private func trackingSavingsLabel(_ budget: BudgetMonth, currentMonth: String) -> String {
    budget.month < currentMonth ? "Saved" : "Projected"
}

/// Clean-style summary card: a 2x2 grid whose reading order follows the
/// money — came in, allocated, went out, left over. Two rows because four
/// currency amounts don't fit across narrow devices.
struct CleanBudgetSummary: View {
    @EnvironmentObject var budgetStore: BudgetStore
    let budget: BudgetMonth
    let showsBudgeted: Bool
    var collapse: HeaderCollapse?

    var body: some View {
        VStack(spacing: 0) {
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
            .padding(.bottom, 12)
            .foldsAway(.totals, in: collapse)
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
                        valueColor: budgetResultColor(toBudget, isMasked: budgetStore.hideBalances, accent: budgetStore.accent),
                        alignment: .trailing
                    )
                } else {
                    let value = trackingSavings(
                        budget,
                        currentMonth: budgetStore.currentMonthString(),
                        excluding: budgetStore.excludedFromSpentCategoryIds
                    )
                    SummaryStat(
                        label: trackingSavingsLabel(budget, currentMonth: budgetStore.currentMonthString()),
                        value: budgetStore.displayBalance(value),
                        valueColor: budgetResultColor(value, isMasked: budgetStore.hideBalances, accent: budgetStore.accent),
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
                    .foregroundStyle(budgetResultColor(amount, isMasked: budgetStore.hideBalances, accent: budgetStore.accent))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .animatedAmount(value)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity)
            .glassSurface(
                in: .card,
                fill: Color(.secondarySystemGroupedBackground)
            )
            .contentShape(.card)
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
        // the Clean table is a ScrollView.)
        Button(action: onToggleCollapse) {
            // Dims the label alone: a see-through bar shows the rows under it
            // and stops taking touches over the table.
            headerContent
                .opacity(isHidden ? 0.5 : 1)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityHint(ReportStrings.text("Toggles the group's categories", locale: locale, bundle: .main))
        // The bar (not just the label) is the menu's view, so the long-press
        // highlight spans the full row.
        .glassSectionBar(fill: Color(.systemGroupedBackground))
        .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 14, style: .continuous))
        .contentShape(Rectangle())
        .contextMenu {
            actions
        }
    }

    /// Typography and layout of the Accounts tab's On Budget header: title
    /// leading, amount and disclosure chevron trailing, 44 pt tall.
    private var headerContent: some View {
        HStack(spacing: 8) {
            Text(name)
                .font(.headline.weight(.semibold))
                .foregroundStyle(.primary)
                .lineLimit(2)
                .minimumScaleFactor(0.8)
                .padding(.leading, 8)
            Spacer(minLength: 8)
            if let receivedTotal {
                Text("Received \(budgetStore.displayBalance(receivedTotal))")
                    .font(.headline.weight(.regular))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            } else if let balanceTotal {
                Text(budgetStore.displayBalance(balanceTotal))
                    .font(.headline.weight(.regular))
                    .foregroundStyle(budgetStore.signedAmountColor(balanceTotal, when: budgetStore.displayedCents(balanceTotal) < 0))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            DisclosureChevron(isExpanded: !isCollapsed)
                .frame(width: 12, height: 20)
                .accessibilityHidden(true)
        }
        .frame(minHeight: 44)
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
                        .foregroundColor(budgetStore.signedAmountColor(income.received, when: income.received > 0))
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
    func progressAccessibilityLabel(
        locale: Locale,
        hidingDecimalPlaces: Bool = false
    ) -> String {
        if usesGoalProgress {
            return ReportStrings.format(
                "%@, %lld percent of goal",
                statusState(hidingDecimalPlaces: hidingDecimalPlaces).statusText(locale: locale),
                Int64((progressFraction(inverted: false) * 100).rounded()),
                locale: locale
            )
        }
        return ReportStrings.format(
            "%@, spent %lld percent of available",
            progressState(hidingDecimalPlaces: hidingDecimalPlaces).statusText(locale: locale),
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

    private var statusState: CategoryProgressState {
        category.statusState(hidingDecimalPlaces: budgetStore.hideDecimalPlaces)
    }

    private var statusColor: Color {
        budgetStore.categoryStatusDotColor(for: statusState)
    }

    private var trackTint: Color {
        statusState.trackColor(
            status: statusColor,
            inverted: budgetStore.showInverseBudgetProgressBars
        )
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
        .accessibilityLabel(category.progressAccessibilityLabel(
            locale: locale,
            hidingDecimalPlaces: budgetStore.hideDecimalPlaces
        ))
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
struct EditBudgetAmountTarget: Identifiable {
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
struct EditBudgetAmountSheet: View {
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
    /// The days the month covers, when it isn't a calendar month.
    var dates: String?
    /// Off where arrows beside the month already say it can be changed.
    var showsChevron = true
    @Environment(\.locale) private var locale
    @State private var isShowingMonthGrid = false
    @State private var displayedYear = Calendar.current.component(.year, from: Date())

    var body: some View {
        Button {
            displayedYear = Self.year(fromMonth: selectedMonth)
            isShowingMonthGrid = true
        } label: {
            VStack(spacing: 0) {
                HStack(spacing: 6) {
                    Text(Self.shortTitle(for: selectedMonth, locale: locale))
                        .font(.headline)
                        .lineLimit(1)
                    if showsChevron {
                        Image(systemName: "chevron.down")
                            .font(.caption.weight(.semibold))
                    }
                }
                if let dates {
                    Text(dates)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            // Dates that cross a year can be wider than the toolbar has room for.
            .minimumScaleFactor(0.6)
            .contentShape(.rect)
        }
        // Keep the month fully spoken even though the toolbar uses an abbreviation.
        .accessibilityLabel([Self.title(for: selectedMonth, locale: locale), dates].compactMap(\.self).joined(separator: ", "))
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

/// Where the group headers are relative to the top bar, so the bar's header can
/// be the one at the top and be pushed out by the next as it arrives. Watched
/// by the headers alone, so scrolling doesn't rebuild the table.
@MainActor
final class StickyGroupTracker: ObservableObject {
    struct State: Equatable {
        /// The group at the top of the table; nil until the first measurement.
        var current: String?
        /// The group arriving below it, while it is pushing `current` out.
        var next: String?
        /// How far `next` has pushed `current` up, in points.
        var push: CGFloat = 0
    }

    @Published private(set) var state = State()
    /// Not published: only `state`, worked out from them, is drawn.
    var barBottom: CGFloat = 0 {
        didSet { recompute() }
    }

    var headerHeight: CGFloat = 44 {
        didSet { recompute() }
    }

    /// The groups in table order. A filter or a hidden group can take away the
    /// current one without any header moving, so this has to recompute too.
    var order: [String] = [] {
        didSet {
            tops = tops.filter { order.contains($0.key) }
            recompute()
        }
    }

    /// Last reported top of each header. A header scrolled out of the lazy
    /// list keeps its last value, which still says it is above the bar.
    private var tops: [String: CGFloat] = [:]

    func setTop(_ y: CGFloat, for id: String) {
        guard tops[id] != y else { return }
        tops[id] = y
        recompute()
    }

    /// A header scrolled past without ever being laid out can't report that it
    /// came back, so the top of the table forgets them all.
    func reset() {
        tops.removeAll()
        recompute()
    }

    private func recompute() {
        var index = 0
        for (i, id) in order.enumerated() {
            // Attached once its top has risen a header's height above the bar's
            // bottom edge, where the previous header is fully out.
            if let top = tops[id], top <= barBottom - headerHeight + 0.5 {
                index = i
            }
        }
        var next = State(current: order.indices.contains(index) ? order[index] : nil)
        if order.indices.contains(index + 1), let top = tops[order[index + 1]] {
            // Pushing from the moment the next header reaches the bar's bottom edge.
            let push = min(max(barBottom - top, 0), headerHeight)
            if push > 0 {
                next.next = order[index + 1]
                next.push = push
            }
        }
        if next != state {
            state = next
        }
    }
}

/// The bar's header: the group at the top of the table, with the next group's
/// header pushing it up and out of the bar as that group's header arrives.
struct StickyGroupObserver<Header: View>: View {
    @ObservedObject var tracker: StickyGroupTracker
    /// Shown until the first measurement says otherwise.
    let first: String?
    /// The Bool is true for the incoming header, still sliding in.
    let header: (String, Bool) -> Header
    @State private var height: CGFloat = 44

    init(_ tracker: StickyGroupTracker, first: String?, @ViewBuilder header: @escaping (String, Bool) -> Header) {
        self.tracker = tracker
        self.first = first
        self.header = header
    }

    var body: some View {
        let state = tracker.state
        if let current = state.current ?? first {
            // The hidden copy sizes the bar, so its height never changes.
            header(current, false)
                .hidden()
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: {
                    height = $0.height
                    tracker.headerHeight = $0.height
                    tracker.barBottom = $0.maxY
                }
                .overlay(alignment: .top) {
                    ZStack(alignment: .top) {
                        header(current, false)
                            .offset(y: -state.push)
                        if let next = state.next {
                            header(next, true)
                                .offset(y: height - state.push)
                        }
                    }
                }
                // A mask, not `clipped()`: Liquid Glass draws outside a plain clip.
                // Open at the bottom, so the incoming panel is drawn whole here
                // while the table's own copy of it is hidden: one piece of
                // glass, not two tones meeting at the bar's edge.
                .mask { Rectangle().padding(.bottom, -height) }
        }
    }
}

/// Reports where a group header is, so the bar can follow it.
private struct ScrolledPastTracker: ViewModifier {
    let id: String
    @ObservedObject var tracker: StickyGroupTracker
    /// False where no header is pinned: the tracker would hide the next one.
    let isEnabled: Bool

    func body(content: Content) -> some View {
        content
            // While the bar draws this header sliding in, it is the only copy.
            .opacity(tracker.state.next == id ? 0 : 1)
            .onGeometryChange(for: CGFloat.self) { proxy in
                (proxy.frame(in: .global).minY * 2).rounded() / 2
            } action: { top in
                if isEnabled {
                    tracker.setTop(top, for: id)
                }
            }
    }
}
