import SwiftUI

struct SmartInboxView: View {
    @EnvironmentObject private var store: BudgetStore
    let budgetId: String
    @State private var items: [SmartInboxItem] = []
    @State private var priority: SmartInboxAI.Priority?
    @State private var loaded = false
    @State private var editing: SmartInboxItem?
    @State private var draft: Rule?
    @State private var merging: SmartInboxItem?
    @State private var busy = false

    var body: some View {
        List {
            if !items.isEmpty {
                AIReviewSection(
                    feature: .smartInbox, header: "AI priority", action: "What should I review first?",
                    setup: "Set up AI in More → AI Assistant to prioritize suggestions.",
                    actionID: "smartInbox.prioritize",
                    provided: .init(inboxCounts: Dictionary(grouping: items, by: \.kind).mapValues(\.count)),
                    prompt: SmartInboxAI.prompt, parse: SmartInboxAI.priority, result: $priority
                ) { priority in
                    Text(verbatim: priority.reason)
                        .accessibilityIdentifier("smartInbox.priority")
                }
                .id(items.map(\.id))
            }
            Section {
                ForEach(orderedItems) { item in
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

    private var orderedItems: [SmartInboxItem] {
        guard let first = priority?.first else { return items }
        return items.filter { $0.kind == first } + items.filter { $0.kind != first }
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
                    priority = nil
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
        let updated = SmartInboxItem.suggestions(
            transactions: rows, payees: store.payees,
            categories: store.categoryGroups.filter { !$0.hidden }.flatMap(\.categories),
            rules: store.rulesSupported ? store.rules : nil,
            context: RuleContext(accounts: store.accounts)
        ).filter { !dismissed.contains($0.id) }
        if updated != items {
            priority = nil
            items = updated
        }
        loaded = true
    }
}
