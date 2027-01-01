import SwiftUI

/// Every transaction still needing a category, for triage (GH #26). Mirrors
/// the WebUI's "uncategorized" pseudo-account: on-budget accounts only, split
/// children included, transfers excluded unless the other side is off-budget.
/// Tapping a row opens a category picker; picking one saves immediately. The
/// `uncategorizedTapAction` setting swaps that for the full editor (GH #260).
struct UncategorizedTransactionsView: View {
    private struct EditingRequest: Identifiable {
        let transaction: Transaction
        let startsSplit: Bool

        var id: String { "\(transaction.id)-\(startsSplit ? "split" : "edit")" }
    }

    @EnvironmentObject var budgetStore: BudgetStore

    @State private var transactions: [Transaction] = []
    @State private var suggestions: [String: Category] = [:]
    @State private var searchText = ""
    @State private var loaded = false
    @State private var categorizing: Transaction?
    @State private var pickedCategoryId: String?
    @State private var editingRequest: EditingRequest?
    @State private var isSelecting = false
    @State private var selectedTransactionIds: Set<String> = []
    @State private var pendingSplitTransaction: Transaction?

    private var filteredTransactions: [Transaction] {
        if searchText.isEmpty {
            return transactions
        }
        let matcher = TransactionSearchMatcher(searchText)
        return transactions.filter { matcher.matches($0) }
    }

    private func transactionRow(_ transaction: Transaction, showDate: Bool) -> some View {
        Button {
            if isSelecting {
                selectedTransactionIds.formSymmetricDifference([transaction.id])
            } else if budgetStore.uncategorizedTapAction.opensEditor(for: transaction) {
                editingRequest = EditingRequest(transaction: transaction, startsSplit: false)
            } else {
                pickedCategoryId = nil
                categorizing = transaction
            }
        } label: {
            VStack(alignment: .leading) {
                // Split children keep an inert dot: their cleared state follows
                // the parent's.
                TransactionRow(
                    transaction: transaction,
                    showDate: showDate,
                    isSelectionMode: isSelecting,
                    isSelected: selectedTransactionIds.contains(transaction.id),
                    onToggleCleared: !isSelecting && transaction.parentId == nil ? {
                        Task {
                            await budgetStore.toggleCleared(transaction)
                            await reload()
                        }
                    } : nil
                )
                if let suggestion = suggestions[transaction.id] {
                    Label {
                        Text("Suggested category: \(suggestion.name)")
                    } icon: {
                        Image(systemName: "lightbulb")
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("uncategorized.suggestion.\(transaction.id)")
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("uncategorized.transactionRow.\(transaction.id)")
        .modifier(TransactionSelectionGesture(isSelectionMode: $isSelecting, onToggleSelect: {
            selectedTransactionIds.formSymmetricDifference([transaction.id])
        }))
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            // Split children only get the categorize tap: the edit form has no
            // split support, and deleting one leg would break the parent's
            // amount.
            if !isSelecting, transaction.parentId == nil {
                Button(role: .destructive) {
                    Task {
                        await budgetStore.deleteTransaction(transaction)
                        await reload()
                    }
                } label: {
                    Label("Delete", systemImage: "trash")
                }
                Button {
                    editingRequest = EditingRequest(transaction: transaction, startsSplit: false)
                } label: {
                    Label("Edit", systemImage: "pencil")
                }
                .tint(.yellow)
            }
        }
    }

    var body: some View {
        Group {
            if transactions.isEmpty, loaded {
                ContentUnavailableView(
                    "All Categorized",
                    systemImage: "checkmark.circle",
                    description: Text("Every transaction has a category")
                )
            } else {
                List {
                    if !transactions.isEmpty, filteredTransactions.isEmpty {
                        ContentUnavailableView.search(text: searchText)
                    }
                    if budgetStore.transactionDisplayMode == .groupedByDate {
                        ForEach(filteredTransactions.groupedByDate()) { group in
                            Section(group.title) {
                                ForEach(group.transactions) { transaction in
                                    transactionRow(transaction, showDate: false)
                                }
                            }
                        }
                    } else {
                        ForEach(filteredTransactions) { transaction in
                            transactionRow(transaction, showDate: true)
                        }
                    }
                }
            }
        }
        .readableWidth()
        .navigationTitle("Uncategorized")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $searchText, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search transactions")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(isSelecting ? "Done" : "Select") {
                    withAnimation { isSelecting.toggle() }
                }
                .accessibilityIdentifier("uncategorized.selectionMode")
            }
        }
        .safeAreaInset(edge: .bottom) {
            if isSelecting {
                TransactionBulkActionBar(
                    transactions: filteredTransactions,
                    selectedIds: $selectedTransactionIds,
                    isSelecting: $isSelecting,
                    showsSplitAction: true,
                    splitActionDisabledReason: splitActionDisabledReason(for: selectedTransactions),
                    onSplit: {
                        pendingSplitTransaction = selectedTransactions.first
                    },
                    onCategoryPickerDismiss: presentPendingSplit
                )
            }
        }
        .toolbar(isSelecting ? .hidden : .visible, for: .tabBar)
        .task { await reload() }
        .onChange(of: isSelecting) {
            if !isSelecting {
                selectedTransactionIds.removeAll()
            }
        }
        .onChange(of: budgetStore.dataVersion) {
            Task { await reload() }
        }
        .refreshable {
            await budgetStore.sync()
            await reload()
        }
        .sheet(item: $categorizing, onDismiss: presentPendingSplit) { transaction in
            NavigationStack {
                CategoryPickerView(
                    selectedCategoryId: $pickedCategoryId,
                    suggestion: suggestions[transaction.id],
                    showsSplitAction: Self.canSplitSelectedTransactions([transaction]),
                    onSplit: {
                        pendingSplitTransaction = transaction
                    },
                    onPick: {
                        Task { await assignCategory(pickedCategoryId, to: transaction) }
                    }
                )
            }
        }
        .sheet(item: $editingRequest, onDismiss: {
            Task { await reload() }
        }) { request in
            AddTransactionView(editing: request.transaction, startsSplit: request.startsSplit)
                .environmentObject(budgetStore)
        }
    }

    nonisolated static func canSplitSelectedTransactions(_ rows: [Transaction]) -> Bool {
        guard rows.count == 1, let transaction = rows.first else { return false }
        return transaction.parentId == nil && !transaction.isParent
            && transaction.transferId == nil && transaction.transferAcct == nil
            && !transaction.reconciled
    }

    private func splitActionDisabledReason(for rows: [Transaction]) -> String? {
        guard Self.canSplitSelectedTransactions(rows) else {
            return String(localized: "Select one eligible transaction to split")
        }
        return nil
    }

    private func presentPendingSplit() {
        guard let transaction = pendingSplitTransaction else { return }
        pendingSplitTransaction = nil
        withAnimation { isSelecting = false }
        editingRequest = EditingRequest(transaction: transaction, startsSplit: true)
    }

    private var selectedTransactions: [Transaction] {
        transactions.filter { selectedTransactionIds.contains($0.id) }
    }

    private func reload() async {
        let previousSelection = selectedTransactionIds
        transactions = await budgetStore.fetchUncategorizedTransactions()
        selectedTransactionIds.formIntersection(transactions.map(\.id))
        if isSelecting, !previousSelection.isEmpty, selectedTransactionIds.isEmpty {
            withAnimation { isSelecting = false }
        }
        loaded = true
        suggestions = [:]
        let rows = transactions
        let matches = await budgetStore.categorySuggestions(for: rows)
        if transactions == rows {
            suggestions = matches
        }
    }

    private func assignCategory(_ categoryId: String?, to transaction: Transaction) async {
        guard let categoryId else { return }
        var updated = transaction
        updated.categoryId = categoryId
        updated.categoryName = budgetStore.categoryGroups
            .flatMap(\.categories)
            .first { $0.id == categoryId }?
            .name
        do {
            try await budgetStore.withImpactCue(for: [transaction, updated]) {
                try await budgetStore.updateTransaction(updated, original: transaction)
            }
        } catch {
            budgetStore.error = "Failed to categorize transaction: \(error.localizedDescription)"
        }
        await reload()
    }
}

#Preview {
    NavigationStack {
        UncategorizedTransactionsView()
            .environmentObject(BudgetStore.previewInstance())
    }
}
