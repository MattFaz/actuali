import SwiftUI

struct SubscriptionsReportView: View {
    @EnvironmentObject private var store: BudgetStore
    @State private var candidates: [SubscriptionCandidate]?
    @State private var loadError: String?

    var body: some View {
        Group {
            if let loadError {
                ContentUnavailableView("Could not load reports", systemImage: "exclamationmark.triangle",
                                       description: Text(loadError))
            } else if let candidates {
                if candidates.isEmpty {
                    ContentUnavailableView("No recurring charges found", systemImage: "repeat.circle")
                } else {
                    List {
                        if let cost = Int(exactly: candidates.reduce(Int128(0)) { $0 + Int128($1.monthlyCost) }),
                           let delta = Int(exactly: candidates.reduce(Int128(0)) { $0 + Int128($1.monthlyChange) }) {
                            Section {
                                LabeledContent("Estimated monthly cost", value: store.displayBalance(cost))
                                change(delta)
                            }
                        }
                        Section("Possible subscriptions") {
                            ForEach(candidates) { candidate in
                                DisclosureGroup {
                                    ForEach(candidate.charges) { charge in
                                        LabeledContent(charge.dateFormatted, value: store.displayBalance(-charge.amount))
                                    }
                                } label: {
                                    VStack(alignment: .leading, spacing: 5) {
                                        LabeledContent(candidate.latest.payeeName ?? String(localized: "Unknown payee"),
                                                       value: store.displayBalance(candidate.monthlyCost))
                                        if let account = store.accounts.first(where: { $0.id == candidate.latest.accountId }) {
                                            Text(account.name)
                                        }
                                        HStack {
                                            frequency(candidate.cadence)
                                            if candidate.isScheduled {
                                                Label("Scheduled", systemImage: "calendar")
                                            }
                                        }
                                        .foregroundStyle(.secondary)
                                        change(candidate.monthlyChange)
                                    }
                                }
                                .accessibilityIdentifier("subscriptions.charge.\(candidate.id)")
                            }
                        }
                    }
                    .refreshable { await load() }
                }
            } else {
                ProgressView()
            }
        }
        .navigationTitle("Subscriptions")
        .task(id: store.databaseForLogger.map(ObjectIdentifier.init)) {
            candidates = nil
            loadError = nil
            await load()
        }
    }

    @ViewBuilder
    private func change(_ cents: Int) -> some View {
        if cents != 0 {
            LabeledContent("Monthly change", value: (cents > 0 && !store.hideBalances ? "+" : "") + store.displayBalance(cents))
        }
    }

    private func frequency(_ cadence: SubscriptionCandidate.Cadence) -> Text {
        switch cadence {
        case .weekly: Text("Weekly")
        case .monthly: Text("Monthly")
        case .quarterly: Text("Quarterly")
        case .yearly: Text("Yearly")
        }
    }

    private func load() async {
        guard let database = store.databaseForLogger else {
            candidates = []
            return
        }
        do {
            let results = try await database.fetchSubscriptions()
            guard !Task.isCancelled, database === store.databaseForLogger else { return }
            candidates = results
            loadError = nil
        } catch {
            guard !Task.isCancelled, database === store.databaseForLogger else { return }
            loadError = error.localizedDescription
        }
    }
}
