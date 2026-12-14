import SwiftUI

/// Every transaction still needing a category, for triage (GH #26). Mirrors
/// the WebUI's "uncategorized" pseudo-account: on-budget accounts only, split
/// children included, transfers excluded unless the other side is off-budget.
/// Tapping a row opens a category picker; picking one saves immediately. The
/// `uncategorizedTapAction` setting swaps that for the full editor (GH #260).
struct UncategorizedTransactionsView: View {
    @EnvironmentObject var budgetStore: BudgetStore

    @State private var transactions: [Transaction] = []
    @State private var suggestions: [String: Category] = [:]
    @State private var searchText = ""
    @State private var loaded = false
    @State private var categorizing: Transaction?
    @State private var pickedCategoryId: String?
    @State private var editingTransaction: Transaction?

    private var filteredTransactions: [Transaction] {
        if searchText.isEmpty {
            return transactions
        }
        let matcher = TransactionSearchMatcher(searchText)
        return transactions.filter { matcher.matches($0) }
    }

    private func transactionRow(_ transaction: Transaction, showDate: Bool) -> some View {
        Button {
            if budgetStore.uncategorizedTapAction.opensEditor(for: transaction) {
                editingTransaction = transaction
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
                    onToggleCleared: transaction.parentId == nil ? {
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
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            // Split children only get the categorize tap: the edit form has no
            // split support, and deleting one leg would break the parent's
            // amount.
            if transaction.parentId == nil {
                Button(role: .destructive) {
                    Task {
                        await budgetStore.deleteTransaction(transaction)
                        await reload()
                    }
                } label: {
                    Label("Delete", systemImage: "trash")
                }
                Button {
                    editingTransaction = transaction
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
        .task { await reload() }
        .refreshable {
            await budgetStore.sync()
            await reload()
        }
        .sheet(item: $categorizing) { transaction in
            NavigationStack {
                CategoryPickerView(selectedCategoryId: $pickedCategoryId, suggestion: suggestions[transaction.id]) {
                    Task { await assignCategory(pickedCategoryId, to: transaction) }
                }
            }
        }
        .sheet(item: $editingTransaction, onDismiss: {
            Task { await reload() }
        }) { transaction in
            AddTransactionView(editing: transaction)
                .environmentObject(budgetStore)
        }
    }

    private func reload() async {
        transactions = await budgetStore.fetchUncategorizedTransactions()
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
