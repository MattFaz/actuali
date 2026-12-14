import SwiftUI

enum AccountTransactionsScope: String, Hashable {
    case onBudget
    case offBudget

    var title: String {
        switch self {
        case .onBudget: String(localized: "On Budget")
        case .offBudget: String(localized: "Off Budget")
        }
    }

    func accountIds(in accounts: [Account]) -> [String] {
        accounts
            .filter { !$0.closed && $0.offBudget == (self == .offBudget) }
            .map(\.id)
    }

    func scoped(_ entries: [UpcomingScheduleEntry], accounts: [Account]) -> [UpcomingScheduleEntry] {
        let scopedAccountIds = Set(accountIds(in: accounts))
        return entries.filter { entry in
            guard let accountId = entry.schedule.accountId else { return false }
            return scopedAccountIds.contains(accountId)
        }
    }
}

struct TransactionsListView: View {
    @EnvironmentObject var budgetStore: BudgetStore
    var scope: AccountTransactionsScope?
    /// Opens with the search field ready, for the Budget tab's search button.
    var startsSearching = false
    @State private var didStartSearching = false
    @AppStorage("showUpcomingScheduledTransactions") private var showUpcomingSchedules = true
    @State private var pager: TransactionPager?
    @State private var searchText = ""
    @State private var isTransactionSearchActive = false
    @FocusState private var isTransactionSearchFocused: Bool
    @State private var editingTransaction: Transaction?
    @State private var isSelecting = false
    @State private var selectedTransactionIds: Set<String> = []

    private var searchQuery: String? {
        let trimmed = searchText.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? nil : trimmed
    }

    private var upcomingScheduleEntries: [UpcomingScheduleEntry] {
        let entries = budgetStore.upcomingRegisterEntries()
        guard let scope else { return entries }
        return scope.scoped(entries, accounts: budgetStore.accounts)
    }

    nonisolated static func showsEmptyState(
        transactionsEmpty: Bool,
        isLoading: Bool,
        isSearching: Bool,
        statusFilter: TransactionStatusFilter,
        schedulesLoaded: Bool,
        hasUpcomingSchedules: Bool,
        showUpcomingSchedules: Bool = true
    ) -> Bool {
        transactionsEmpty && !isLoading
            && (isSearching || !statusFilter.includesUpcomingSchedules || !showUpcomingSchedules
                || (schedulesLoaded && !hasUpcomingSchedules))
    }

    nonisolated static func showsScheduleLoadFailure(
        transactionsEmpty: Bool,
        isLoading: Bool,
        statusFilter: TransactionStatusFilter,
        schedulesLoaded: Bool,
        scheduleLoadFailed: Bool,
        showUpcomingSchedules: Bool = true
    ) -> Bool {
        statusFilter == .all && showUpcomingSchedules
            && transactionsEmpty && !isLoading && schedulesLoaded && scheduleLoadFailed
    }

    /// Wraps `isSelecting` so every path that leaves selection mode — the
    /// toolbar's Done button, or a row's long-press-to-exit — clears the
    /// selected set the same way. Passed to rows instead of `$isSelecting`
    /// directly so a long press while already selecting can safely toggle
    /// off without leaving stale selected IDs behind.
    private var selectionModeBinding: Binding<Bool> {
        Binding(
            get: { isSelecting },
            set: { newValue in
                withAnimation {
                    isSelecting = newValue
                    if !newValue {
                        selectedTransactionIds.removeAll()
                    }
                }
            }
        )
    }

    /// The pager is created on first use rather than in init because its
    /// fetch closure needs the environment store, which isn't available
    /// until body/task time.
    private func currentPager() -> TransactionPager {
        if let pager {
            return pager
        }
        let store = budgetStore
        let scope = scope
        let created = TransactionPager { offset, limit, search in
            await store.fetchTransactions(
                accountIds: scope?.accountIds(in: store.accounts),
                limit: limit, offset: offset, search: search,
                statusFilter: store.transactionStatusFilter
            )
        }
        pager = created
        return created
    }

    private func reload() async {
        await currentPager().loadFirstPage(search: searchQuery)
    }

    var body: some View {
        let shouldShowUpcomingSchedules = showUpcomingSchedules
            && searchQuery == nil && budgetStore.transactionStatusFilter.includesUpcomingSchedules
        let scheduledEntries = shouldShowUpcomingSchedules && budgetStore.schedulesLoaded
            ? upcomingScheduleEntries : []

        Group {
            if let pager, shouldShowUpcomingSchedules,
               Self.showsScheduleLoadFailure(
                   transactionsEmpty: pager.transactions.isEmpty,
                   isLoading: budgetStore.isLoading,
                   statusFilter: budgetStore.transactionStatusFilter,
                   schedulesLoaded: budgetStore.schedulesLoaded,
                   scheduleLoadFailed: budgetStore.scheduleLoadError != nil,
                   showUpcomingSchedules: showUpcomingSchedules
               ) {
                ContentUnavailableView {
                    Label(
                        String(localized: "Unable to load scheduled transactions"),
                        systemImage: "exclamationmark.triangle"
                    )
                }
            } else if let pager, shouldShowUpcomingSchedules,
                      pager.transactions.isEmpty, !budgetStore.schedulesLoaded {
                ProgressView()
            } else if let pager, Self.showsEmptyState(
                transactionsEmpty: pager.transactions.isEmpty,
                isLoading: budgetStore.isLoading,
                isSearching: searchQuery != nil,
                statusFilter: budgetStore.transactionStatusFilter,
                schedulesLoaded: budgetStore.schedulesLoaded,
                hasUpcomingSchedules: !scheduledEntries.isEmpty,
                showUpcomingSchedules: showUpcomingSchedules
            ) {
                if searchQuery != nil {
                    ContentUnavailableView.search(text: searchText)
                } else if budgetStore.transactionStatusFilter != .all {
                    ContentUnavailableView {
                        Label("No Matching Transactions", systemImage: "line.3.horizontal.decrease.circle")
                    } description: {
                        Text("Try another status filter.")
                    } actions: {
                        Button("Show All Transactions") {
                            budgetStore.transactionStatusFilter = .all
                        }
                    }
                } else {
                    ContentUnavailableView(
                        "No Transactions",
                        systemImage: "list.bullet.rectangle",
                        description: Text("Transactions will appear here once you load a budget")
                    )
                }
            } else if let pager {
                List {
                    if shouldShowUpcomingSchedules {
                        if budgetStore.scheduleLoadError != nil {
                            Section {
                                Label(
                                    String(localized: "Unable to load scheduled transactions"),
                                    systemImage: "exclamationmark.triangle"
                                )
                                .foregroundStyle(.secondary)
                            }
                        }
                        if !scheduledEntries.isEmpty {
                            UpcomingScheduleSections(
                                entries: scheduledEntries
                            )
                        }
                    }
                    if budgetStore.transactionDisplayMode == .groupedByDate {
                        let groups = pager.transactions.groupedByDate()
                        ForEach(groups) { group in
                            Section(group.title) {
                                ForEach(group.transactions) { transaction in
                                    TransactionListRow(
                                        transaction: transaction,
                                        showDate: false,
                                        isSelectionMode: selectionModeBinding,
                                        isSelected: selectedTransactionIds.contains(transaction.id),
                                        editing: $editingTransaction,
                                        onToggleSelect: {
                                            selectedTransactionIds.formSymmetricDifference([transaction.id])
                                        }
                                    )
                                }
                                // The sentinel rides in the last date section
                                // so grouped mode doesn't grow a headerless
                                // section (and its gap) of its own.
                                if pager.hasMore, group.id == groups.last?.id {
                                    TransactionPagingSentinel(pager: pager)
                                }
                            }
                        }
                    } else {
                        ForEach(pager.transactions) { transaction in
                            TransactionListRow(
                                transaction: transaction,
                                isSelectionMode: selectionModeBinding,
                                isSelected: selectedTransactionIds.contains(transaction.id),
                                editing: $editingTransaction,
                                onToggleSelect: {
                                    selectedTransactionIds.formSymmetricDifference([transaction.id])
                                }
                            )
                        }
                        if pager.hasMore {
                            TransactionPagingSentinel(pager: pager)
                        }
                    }
                }
            } else {
                // The pager is created by the `.task` below, which needs a view
                // to attach to; an empty Group drops it (and the title and
                // toolbar) on iOS 18, leaving a blank screen.
                Color.clear
            }
        }
        .readableWidth()
        .quickAddButton(isVisible: !isSelecting)
        .navigationTitle(scope?.title ?? String(localized: "All Accounts"))
        .onDemandSearch(
            text: $searchText,
            isPresented: $isTransactionSearchActive,
            isFocused: $isTransactionSearchFocused,
            prompt: "Search transactions",
            accessibilityPrefix: "transactions",
            minimized: !startsSearching
        )
        .task { await budgetStore.loadSchedules() }
        .task {
            // Once only: coming back from a transaction must not reopen it.
            guard startsSearching, !didStartSearching else { return }
            didStartSearching = true
            // The field can't be presented until the push has finished.
            try? await Task.sleep(for: .milliseconds(600))
            isTransactionSearchActive = true
            try? await Task.sleep(for: .milliseconds(200))
            isTransactionSearchFocused = true
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button(isSelecting ? "Done" : "Select") {
                    selectionModeBinding.wrappedValue.toggle()
                }
                .accessibilityIdentifier("transactions.selectionMode")
            }
            ToolbarItem(placement: .secondaryAction) {
                Toggle(isOn: $budgetStore.showTransactionStatusFilters) {
                    Label("Status Filters", systemImage: "line.3.horizontal.decrease.circle")
                }
            }
            ToolbarItem(placement: .secondaryAction) {
                TransactionGroupingToggle()
            }
            ToolbarItem(placement: .secondaryAction) {
                UpcomingSchedulesVisibilityToggle()
            }
        }
        .safeAreaInset(edge: .bottom) {
            if isSelecting, let pager {
                TransactionBulkActionBar(
                    transactions: pager.transactions,
                    selectedIds: $selectedTransactionIds,
                    isSelecting: $isSelecting
                )
            }
        }
        .toolbar(isSelecting ? .hidden : .visible, for: .tabBar)
        .task(id: searchText) {
            // Debounce keystrokes; the initial (empty) load runs immediately.
            if searchQuery != nil {
                try? await Task.sleep(for: .milliseconds(250))
                if Task.isCancelled {
                    return
                }
            }
            await reload()
        }
        .onChange(of: budgetStore.dataVersion) {
            // The store republished its data — refresh the cached page. This
            // is the single reload path for every mutation (row toggles,
            // deletes, sheet edits, sync, scheduled posts), so those sites
            // carry no reload calls of their own. Concurrent reloads are
            // safe: the pager's generation counter keeps the newest.
            Task { await reload() }
        }
        .onChange(of: budgetStore.transactionStatusFilter) {
            // The pager's fetch closure reads the chip, so a reload is all a
            // chip tap needs.
            Task { await reload() }
        }
        .refreshable {
            await budgetStore.sync()
            await reload()
        }
        .sheet(item: $editingTransaction) { transaction in
            AddTransactionView(editing: transaction)
                .environmentObject(budgetStore)
        }
        .overlay {
            if budgetStore.isLoading {
                ProgressView()
            }
        }
    }
}

/// Tappable `TransactionRow` with the standard edit/delete swipe actions,
/// shared by the all-accounts and account-detail lists. The category and
/// uncategorized lists build their own rows: they suppress tap and swipe on
/// split children and reload after every mutation.
struct TransactionListRow: View {
    @EnvironmentObject private var budgetStore: BudgetStore
    let transaction: Transaction
    var showAccount: Bool = true
    var showDate: Bool = true
    /// A binding, so a long press on the row opens selection mode for every
    /// caller with no extra callback.
    @Binding var isSelectionMode: Bool
    var isSelected: Bool = false
    @Binding var editing: Transaction?
    var onToggleSelect: (() -> Void)?

    /// A counter, not a Bool: `.sensoryFeedback` needs a value that changes
    /// on every long press, and the toolbar Select button must not fire it.
    @State private var longPressCount = 0

    var body: some View {
        Button {
            if isSelectionMode {
                onToggleSelect?()
            } else {
                editing = transaction
            }
        } label: {
            TransactionRow(
                transaction: transaction,
                showAccount: showAccount,
                showDate: showDate,
                isSelectionMode: isSelectionMode,
                isSelected: isSelected,
                onToggleCleared: {
                    Task { await budgetStore.toggleCleared(transaction) }
                }
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("transactionRow.\(transaction.id)")
        // `highPriorityGesture`, not `simultaneousGesture`: this row's label
        // contains its own nested Button (the cleared-status dot), and a
        // merely-simultaneous long press doesn't stop that button's tap from
        // also firing on release — a held cleared dot would toggle cleared
        // status (or open its unlock confirmation) as a side effect of
        // entering selection mode. High priority wins the touch outright
        // once 0.5s is reached, so neither the nested button nor this row's
        // own Button action fires; a tap shorter than that still passes
        // through untouched. Because the row's own release action no longer
        // fires either, this handler selects the row directly.
        //
        // A long press while already in selection mode exits it instead:
        // `isSelectionMode` is bound to the shared selection-mode binding,
        // so setting it false here clears the whole selected set the same
        // way the toolbar's Done button does.
        .highPriorityGesture(
            LongPressGesture(minimumDuration: 0.5).onEnded { _ in
                longPressCount += 1
                withAnimation {
                    if isSelectionMode {
                        isSelectionMode = false
                    } else {
                        isSelectionMode = true
                        onToggleSelect?()
                    }
                }
            }
        )
        .sensoryFeedback(.impact(weight: .medium), trigger: longPressCount)
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if !isSelectionMode {
                Button(role: .destructive) {
                    Task { await budgetStore.deleteTransaction(transaction) }
                } label: {
                    Label("Delete", systemImage: "trash")
                }
                Button {
                    Task { await budgetStore.duplicateTransaction(transaction) }
                } label: {
                    Label("Duplicate", systemImage: "plus.square.on.square")
                }
                .tint(.blue)
                Button {
                    editing = transaction
                } label: {
                    Label("Edit", systemImage: "pencil")
                }
                .tint(.yellow)
            }
        }
    }
}

/// Sentinel row: appearing near the bottom of the list pulls in the next page.
struct TransactionPagingSentinel: View {
    let pager: TransactionPager

    var body: some View {
        HStack {
            Spacer()
            ProgressView()
            Spacer()
        }
        .task { await pager.loadNextPage() }
    }
}

/// Flat-vs-grouped switch for the transaction list toolbars.
///
/// A Toggle rather than the Picker Settings uses: `.secondaryAction` silently
/// drops a Picker when it collapses into the `…` menu (inline or not), while a
/// Toggle renders — same as the "Status Filters" switch beside it.
/// The mode only has two cases, so nothing is lost.
struct TransactionGroupingToggle: View {
    @EnvironmentObject private var budgetStore: BudgetStore

    private var isGrouped: Bool {
        budgetStore.transactionDisplayMode == .groupedByDate
    }

    var body: some View {
        Toggle(isOn: Binding(
            get: { isGrouped },
            set: { budgetStore.transactionDisplayMode = $0 ? .groupedByDate : .flat }
        )) {
            Label(
                "Group by Date",
                systemImage: isGrouped ? "calendar.badge.checkmark" : "calendar"
            )
        }
    }
}

struct TransactionRow: View {
    @EnvironmentObject var budgetStore: BudgetStore
    @Environment(\.locale) private var locale
    let transaction: Transaction
    var showAccount: Bool = true
    var showDate: Bool = true
    var isSelectionMode: Bool = false
    var isSelected: Bool = false
    /// Tap action for the cleared-status dot. Nil leaves the dot inert
    /// (split-child rows, contexts without a reload path). Reconciled rows
    /// confirm before invoking, since the store unlocks them instead.
    var onToggleCleared: (() -> Void)?

    @State private var confirmingUnlock = false

    var accountName: String {
        budgetStore.accounts.first { $0.id == transaction.accountId }?.name
            ?? String(localized: TransactionsListLocalization.unknownAccount, locale: locale)
    }

    private var isInOffBudgetAccount: Bool {
        budgetStore.offBudgetAccountIds.contains(transaction.accountId)
    }

    private var isTransfer: Bool {
        transaction.transferId != nil || transaction.transferAcct != nil
    }

    /// Payee-less rows read "No payee", as the PWA does; "Unknown" read as a
    /// bug (GH #123). Split parents with mixed child payees land here too:
    /// "Split" sits on the category line, so the payee line doesn't repeat it.
    nonisolated static func payeeLabel(payeeName: String?, locale: Locale) -> String {
        if let payeeName,
           !payeeName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return payeeName
        }
        return String(localized: TransactionsListLocalization.noPayee, locale: locale)
    }

    /// Caption under the payee. Off-budget accounts aren't categorized at all
    /// ("Off budget", GH #123); split parents say "Split" (as the PWA does);
    /// transfers that can't take a category show "Transfer" instead of
    /// nagging "Uncategorized" (GH #104).
    nonisolated static func categoryLabel(
        categoryName: String?,
        isParent: Bool,
        isInOffBudgetAccount: Bool,
        isTransfer: Bool,
        needsCategory: Bool,
        locale: Locale
    ) -> String {
        if isInOffBudgetAccount {
            return String(localized: TransactionsListLocalization.offBudget, locale: locale)
        }
        if isParent {
            return String(localized: TransactionsListLocalization.split, locale: locale)
        }
        if categoryName == nil, isTransfer, !needsCategory {
            return String(localized: TransactionsListLocalization.transfer, locale: locale)
        }
        return categoryName
            ?? String(localized: TransactionsListLocalization.uncategorized, locale: locale)
    }

    nonisolated static func metadataAccessibilityLabel(category: String, notes: String) -> String {
        "\(category), \(notes)"
    }

    private var categoryLabel: String {
        Self.categoryLabel(
            categoryName: transaction.categoryName,
            isParent: transaction.isParent,
            isInOffBudgetAccount: isInOffBudgetAccount,
            isTransfer: isTransfer,
            needsCategory: transaction.needsCategory(
                offBudgetAccountIds: budgetStore.offBudgetAccountIds
            ),
            locale: locale
        )
    }

    private var categoryCaption: some View {
        HStack(spacing: 4) {
            if transaction.isParent {
                Image(systemName: "arrow.triangle.branch")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Text(categoryLabel)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    /// Share the category line before wrapping, without flattening intentional
    /// note newlines or separating a tag from the note it belongs to.
    @ViewBuilder
    private func metadataLine(_ notes: String?) -> some View {
        if let notes, !notes.allSatisfy(\.isWhitespace) {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(
                    Array(notes.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).enumerated()),
                    id: \.offset
                ) { index, line in
                    FlowLayout(spacing: 4, lineSpacing: 2) {
                        if index == 0 {
                            categoryCaption
                            if !line.allSatisfy(\.isWhitespace) {
                                FlowLayout.InlineSeparator()
                            }
                        }
                        if line.allSatisfy(\.isWhitespace) {
                            if index != 0 {
                                Text(verbatim: " ").font(.caption)
                            }
                        } else {
                            ForEach(
                                Array(TagFilter.noteSegments(String(line)).enumerated()),
                                id: \.offset
                            ) { _, segment in
                                switch segment {
                                case .text(let text):
                                    ForEach(Array(text.split(whereSeparator: \.isWhitespace).enumerated()), id: \.offset) { _, word in
                                        Text(word)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                case .tag(let rawTag):
                                    tagChip(rawTag)
                                }
                            }
                        }
                    }
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Self.metadataAccessibilityLabel(category: categoryLabel, notes: notes))
        } else {
            categoryCaption
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(categoryLabel)
        }
    }

    private func tagChip(_ rawTag: String) -> some View {
        let match = budgetStore.tagsByName[Tag.normalizeTagName(rawTag).lowercased()]
        let tagColor = match?.swiftUIColor ?? .secondary
        return Text(rawTag)
            .font(.system(size: 10, weight: .semibold))
            .lineLimit(1)
            .padding(.horizontal, 5)
            .padding(.vertical, 1.5)
            .background(tagColor.opacity(0.15), in: Capsule())
            .foregroundStyle(tagColor)
    }

    var body: some View {
        HStack(spacing: 10) {
            if isSelectionMode {
                // In the status dot's slot, not a column of its own: an extra
                // column took width from the payee and notes, so every row
                // re-wrapped on entering and leaving selection.
                Image(systemName: isSelected ? "checkmark.square.fill" : "square")
                    .font(.system(size: 20))
                    .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                    .frame(width: 28, height: 28)
                    .accessibilityIdentifier("transaction.select.\(transaction.id)")
                    .accessibilityLabel(TransactionsListLocalization.selectionLabel(
                        isSelected: isSelected,
                        locale: locale
                    ))
                    // A cleared or reconciled status rides the box's corner,
                    // the way a count rides an app icon: Mark Cleared skips
                    // reconciled rows, and the lock is the only sign of which
                    // those are. Uncleared says nothing, so it shows nothing.
                    .overlay(alignment: .topTrailing) {
                        if transaction.cleared || transaction.reconciled {
                            ClearedIndicator(cleared: transaction.cleared, reconciled: transaction.reconciled)
                                .padding(2)
                                .background(.background, in: Circle())
                                .scaleEffect(0.75)
                                // Out past the box's corner, clear of its
                                // check, within the gap before the payee.
                                .offset(x: 8, y: -7)
                        }
                    }
            } else if let onToggleCleared {
                Button {
                    if transaction.reconciled {
                        confirmingUnlock = true
                    } else {
                        onToggleCleared()
                    }
                } label: {
                    ClearedIndicator(cleared: transaction.cleared, reconciled: transaction.reconciled)
                        // Grow the tap target beyond the 14 pt glyph without
                        // changing the row's layout.
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityIdentifier("transaction.status.\(transaction.id)")
                .accessibilityHint(String(localized: TransactionsListLocalization.togglesCleared, locale: locale))
                .confirmationDialog(
                    "This transaction is reconciled. Unlock it to make changes?",
                    isPresented: $confirmingUnlock,
                    titleVisibility: .visible
                ) {
                    Button("Unlock") { onToggleCleared() }
                }
            } else {
                // Same footprint as the tappable variant so mixed lists
                // (split children under parents) keep their columns aligned.
                ClearedIndicator(cleared: transaction.cleared, reconciled: transaction.reconciled)
                    .frame(width: 28, height: 28)
            }
            // Payee and amount share a line however tall either column gets:
            // centered, a wrapped account name pushed the payee down the row.
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(Self.payeeLabel(payeeName: transaction.payeeName, locale: locale))
                        .font(.body)
                    let note = PurchaseNote(transaction.notes ?? "")
                    metadataLine(note.userText)
                    if let summary = note.summary {
                        Text(verbatim: summary)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .accessibilityIdentifier("purchaseDetails.summary")
                    }
                }
                // Take all the width the amount column leaves. A trailing Spacer
                // would claim half of it, wrapping notes well before the amount.
                .frame(maxWidth: .infinity, alignment: .leading)
                VStack(alignment: .trailing, spacing: 2) {
                    Text(budgetStore.displayBalance(transaction.amount))
                        .foregroundColor(transaction.isOutflow ? .primary : .green)
                    if showAccount {
                        Text(accountName)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.trailing)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: 120, alignment: .trailing)
                    }
                    if let runningBalance = transaction.runningBalance {
                        Text(budgetStore.displayBalance(runningBalance))
                            .foregroundStyle(balanceColor(for: runningBalance))
                            .font(.caption)
                    }
                    if showDate {
                        Text(transaction.dateFormatted)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .padding(.vertical, 2)
        .onChange(of: isSelectionMode) { _, active in
            // The row's long-press gesture spans the cleared-status button
            // too, so a hold on the dot can flip this row into selection
            // mode while that button's own action is still landing. Selection
            // mode removes the button and its confirmationDialog, so a
            // pending confirmingUnlock would otherwise surface later with no
            // toggle behind it.
            if active {
                confirmingUnlock = false
            }
        }
    }
}

struct ClearedIndicator: View {
    @Environment(\.locale) private var locale
    let cleared: Bool
    let reconciled: Bool

    var body: some View {
        Group {
            if reconciled {
                Image(systemName: "lock.fill")
                    .foregroundStyle(.green)
                    .imageScale(.large)
            } else if cleared {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            } else {
                Image(systemName: "circle")
                    .foregroundStyle(.secondary)
            }
        }
        .font(.system(size: 14))
        .accessibilityLabel(TransactionsListLocalization.statusLabel(
            cleared: cleared,
            reconciled: reconciled,
            locale: locale
        ))
    }
}

enum TransactionsListLocalization {
    static let cleared: String.LocalizationValue = "Cleared"
    static let noPayee: String.LocalizationValue = "No payee"
    static let notSelected: String.LocalizationValue = "Not selected"
    static let offBudget: String.LocalizationValue = "Off budget"
    static let reconciled: String.LocalizationValue = "Reconciled"
    static let selected: String.LocalizationValue = "Selected"
    static let split: String.LocalizationValue = "Split"
    static let togglesCleared: String.LocalizationValue = "Toggles cleared status"
    static let transfer: String.LocalizationValue = "Transfer"
    static let uncleared: String.LocalizationValue = "Uncleared"
    static let uncategorized: String.LocalizationValue = "Uncategorized"
    static let unknownAccount: String.LocalizationValue = "Unknown Account"

    static func text(
        _ key: String,
        locale: Locale = .current,
        bundle: Bundle = .main
    ) -> String {
        ReportStrings.text(key, locale: locale, bundle: bundle)
    }

    static func statusLabel(
        cleared: Bool,
        reconciled: Bool,
        locale: Locale = .current,
        bundle: Bundle = .main
    ) -> String {
        text(reconciled ? reconciledKey : (cleared ? clearedKey : unclearedKey),
             locale: locale, bundle: bundle)
    }

    static func selectionLabel(
        isSelected: Bool,
        locale: Locale = .current,
        bundle: Bundle = .main
    ) -> String {
        text(isSelected ? selectedKey : notSelectedKey, locale: locale, bundle: bundle)
    }

    private static let clearedKey = "Cleared"
    private static let reconciledKey = "Reconciled"
    private static let unclearedKey = "Uncleared"
    private static let selectedKey = "Selected"
    private static let notSelectedKey = "Not selected"
}

#Preview {
    NavigationStack {
        TransactionsListView()
    }
    .environmentObject(BudgetStore.previewInstance())
}
