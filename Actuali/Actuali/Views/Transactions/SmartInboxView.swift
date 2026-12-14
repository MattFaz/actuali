import SwiftUI

struct SmartInboxView: View {
    @EnvironmentObject private var store: BudgetStore
    let budgetId: String
    @State private var items: [SmartInboxItem] = []
    @State private var loaded = false
    @State private var editing: SmartInboxItem?
    @State private var draft: Rule?
    @State private var merging: SmartInboxItem?
    @State private var busy = false

    var body: some View {
        List {
            Section {
                ForEach(items) { item in
                    row(item)
                }
            } footer: {
                if loaded, !items.isEmpty {
                    Text("Based on up to 500 recent transactions. Suggestions stay on this device.")
                }
            }
        }
        .overlay {
            if !loaded {
                ProgressView()
            } else if items.isEmpty {
                ContentUnavailableView("Nothing to review", systemImage: "tray")
            }
        }
        .navigationTitle("Smart Inbox")
        .disabled(busy)
        .task(id: store.dataVersion) { await reload() }
        .refreshable { await reload() }
        .sheet(item: $editing, onDismiss: refresh) { item in
            switch item.suggestion {
            case .category(let category):
                AddTransactionView(editing: item.transaction, suggestedCategory: category)
            case .payee(let payee):
                AddTransactionView(editing: item.transaction, suggestedPayee: payee)
            default:
                AddTransactionView(editing: item.transaction)
            }
        }
        .sheet(item: $draft, onDismiss: refresh) { rule in
            NavigationStack { RuleEditorView(rule: rule, isSuggestion: true) }
        }
    }

    private func row(_ item: SmartInboxItem) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            switch item.suggestion {
            case .category(let category):
                Label("Suggested category", systemImage: "folder")
                Text(category.name).bold()
            case .payee(let payee):
                Label("Payee match", systemImage: "person")
                Text(item.transaction.importedPayee ?? "")
                Text(payee.name).bold()
            case .duplicate(let other):
                Label("Possible duplicate", systemImage: "doc.on.doc")
                TransactionRow(transaction: other)
            case .priceRise(let previous):
                Label("Scheduled payment increased", systemImage: "chart.line.uptrend.xyaxis")
                TransactionRow(transaction: previous)
            case .rule:
                Label("Suggested rule", systemImage: "list.bullet.rectangle")
                if let rule = item.ruleDraft {
                    RuleRow(rule: rule, summary: store.ruleSummary, isOwnedBySchedule: false)
                }
            }
            TransactionRow(transaction: item.transaction)
            HStack {
                if let other = item.mergeCandidate {
                    Button("Merge") { merging = item }
                        .accessibilityIdentifier("smartInbox.merge.\(item.id)")
                        .confirmationDialog("Merge these two transactions?", isPresented: Binding(
                            get: { merging?.id == item.id },
                            set: {
                                if !$0 {
                                    merging = nil
                                }
                            }
                        ), titleVisibility: .visible) {
                            Button("Merge", role: .destructive) {
                                busy = true
                                Task {
                                    defer { busy = false }
                                    guard store.currentBudgetId == budgetId else { return }
                                    await store.mergeTransactions(item.transaction, other)
                                    await reload()
                                }
                            }
                        }
                }
                Button("Review") {
                    if let rule = item.ruleDraft {
                        draft = rule
                    } else {
                        editing = item
                    }
                }
                .accessibilityIdentifier("smartInbox.review.\(item.id)")
                Spacer()
                Button("Dismiss") {
                    item.dismiss(in: budgetId)
                    items.removeAll { $0.id == item.id }
                }
                .accessibilityIdentifier("smartInbox.dismiss.\(item.id)")
            }
            .buttonStyle(.bordered)
        }
        .padding(.vertical, 4)
    }

    private func refresh() {
        Task { await reload() }
    }

    private func reload() async {
        guard store.currentBudgetId == budgetId else { return }
        let accounts = store.accounts.filter { !$0.offBudget && !$0.closed }.map(\.id)
        let rows = accounts.isEmpty ? [] : await store.fetchTransactions(
            accountIds: accounts, endDate: Transaction.yyyymmdd(from: Date()), limit: 500
        )
        await store.loadRules()
        guard !Task.isCancelled, store.currentBudgetId == budgetId else { return }
        let dismissed = SmartInboxItem.dismissed(in: budgetId)
        items = SmartInboxItem.suggestions(
            transactions: rows, payees: store.payees,
            categories: store.categoryGroups.filter { !$0.hidden }.flatMap(\.categories),
            rules: store.rulesSupported ? store.rules : nil
        ).filter { !dismissed.contains($0.id) }
        loaded = true
    }
}
