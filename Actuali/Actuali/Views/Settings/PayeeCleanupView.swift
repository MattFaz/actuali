import SwiftUI

struct PayeeCleanupView: View {
    @EnvironmentObject private var store: BudgetStore
    @State private var suggestions: [PayeeCleanup.Suggestion]?
    @State private var review: PayeeCleanup.Suggestion?
    @State private var match: PayeeCleanupAI.Match?
    @State private var saving = false
    @State private var failure: String?

    var body: some View {
        List {
            if let failure {
                Text(verbatim: failure).foregroundStyle(.red)
            }
            if let suggestions {
                if suggestions.isEmpty {
                    ContentUnavailableView(String(localized: "No suggestions available"), systemImage: "checkmark.circle")
                } else {
                    ForEach(suggestions) { suggestion in
                        Button {
                            match = nil
                            review = suggestion
                        } label: {
                            VStack(alignment: .leading) {
                                Text(verbatim: change(suggestion))
                                Text(verbatim: detail(suggestion)).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .accessibilityIdentifier("payeeCleanup.review.\(suggestion.id)")
                    }
                }
            } else if failure == nil {
                ProgressView()
            }
        }
        .disabled(saving)
        .navigationTitle(String(localized: "Payee Cleanup"))
        // ponytail: scan all live rows on entry and after review. For large budgets,
        // narrow the query to eligible transactions before loading them.
        .task { await load() }
        .sheet(item: $review) { suggestion in
            NavigationStack {
                List {
                    Section {
                        Text(verbatim: suggestion.source)
                        Text(verbatim: detail(suggestion)).foregroundStyle(.secondary)
                    }
                    if suggestion.payee == nil, suggestion.source.count <= 200 {
                        AIReviewSection(
                            feature: .payeeCleanup, header: "AI Assistant", action: "Match with AI",
                            setup: "Set up AI in More → AI Assistant to match payees.",
                            actionID: "payeeCleanup.match", provided: .init(transactionDescription: suggestion.source),
                            prompt: PayeeCleanupAI.prompt, parse: PayeeCleanupAI.match, result: $match
                        ) { result in
                            if let name = result.name, let target = PayeeCleanup(payees: store.payees).matching(name, for: suggestion.transaction) {
                                saveSection(suggestion, target: target)
                            } else {
                                Text("No matching payee found.")
                            }
                        }
                    }
                    Section("Local suggestion") {
                        saveSection(suggestion, target: nil)
                    }
                }
                .navigationTitle("Payee Cleanup")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { review = nil }
                    }
                }
            }
        }
    }

    @ViewBuilder private func saveSection(_ suggestion: PayeeCleanup.Suggestion, target: Payee?) -> some View {
        Text(verbatim: target?.name ?? suggestion.name).bold()
        Text(verbatim: target == nil ? explanation(suggestion) : String(localized: "Change the payee for this transaction only?"))
            .foregroundStyle(.secondary)
        Button("Save Changes") {
            review = nil
            Task { await apply(suggestion, match: target) }
        }
        .accessibilityIdentifier(target == nil ? "payeeCleanup.saveLocal" : "payeeCleanup.saveMatch")
    }

    private func change(_ suggestion: PayeeCleanup.Suggestion) -> String {
        "\(suggestion.source) → \(suggestion.name)"
    }

    private func detail(_ suggestion: PayeeCleanup.Suggestion) -> String {
        let row = suggestion.transaction
        let account = store.accounts.first { $0.id == row.accountId }?.name
        return [account, row.dateFormatted, store.formatCurrency(row.amount)].compactMap(\.self).joined(separator: " · ")
    }

    private func explanation(_ suggestion: PayeeCleanup.Suggestion) -> String {
        if suggestion.payee == nil {
            return String(localized: "Create this payee and use it for this transaction?")
        }
        if suggestion.source == suggestion.name, suggestion.transaction.payeeId != nil {
            return String(localized: "Switch this transaction to another payee with the same name? Both payees will remain.")
        }
        return String(localized: "Change the payee for this transaction only?")
    }

    private func load() async {
        do {
            let snapshot = try await store.fetchAllLiveTransactions()
            let result = try await PayeeCleanup.suggestions(transactions: snapshot.transactions, payees: store.payees)
            try Task.checkCancellation()
            suggestions = result
            failure = nil
        } catch {
            if !Task.isCancelled {
                suggestions = nil
                failure = error.localizedDescription
            }
        }
    }

    private func apply(_ suggestion: PayeeCleanup.Suggestion, match: Payee?) async {
        saving = true
        defer { saving = false }
        failure = nil
        do {
            let applied = try await store.applyPayeeCleanup(suggestion, match: match)
            await load()
            if !applied, failure == nil {
                failure = String(localized: "This suggestion has changed. Review the updated list.")
            }
        } catch {
            failure = error.localizedDescription
        }
    }
}
