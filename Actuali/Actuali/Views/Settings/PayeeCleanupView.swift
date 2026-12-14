import SwiftUI

struct PayeeCleanupView: View {
    @EnvironmentObject private var store: BudgetStore
    @State private var suggestions: [PayeeCleanup.Suggestion]?
    @State private var review: PayeeCleanup.Suggestion?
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
        .task(id: store.dataVersion) { await load() }
        .alert(item: $review) { suggestion in
            Alert(
                title: Text(verbatim: change(suggestion)),
                message: Text(verbatim: detail(suggestion) + "\n\n" + explanation(suggestion)),
                primaryButton: .default(Text(String(localized: "Save Changes"))) {
                    Task { await apply(suggestion) }
                },
                secondaryButton: .cancel()
            )
        }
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
        } catch {
            if !Task.isCancelled {
                suggestions = nil
                failure = error.localizedDescription
            }
        }
    }

    private func apply(_ suggestion: PayeeCleanup.Suggestion) async {
        saving = true
        defer { saving = false }
        failure = nil
        do {
            if try await store.applyPayeeCleanup(suggestion) == false {
                failure = String(localized: "This suggestion has changed. Review the updated list.")
                await load()
            }
        } catch {
            failure = error.localizedDescription
        }
    }
}
