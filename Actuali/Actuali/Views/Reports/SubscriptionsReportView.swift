import SwiftUI

struct SubscriptionsReportView: View {
    @EnvironmentObject private var store: BudgetStore
    @State private var candidates: [SubscriptionCandidate]?
    @AppStorage(LLMSettings.enabledKey) private var aiEnabled = false
    @State private var likely: Set<String>?
    @State private var loadError: String?

    /// Only unscheduled charges go to AI: a scheduled one needs nothing, and its payee stays on this device.
    nonisolated static func unscheduledPayeeNames(_ candidates: [SubscriptionCandidate]) -> [String] {
        Set(candidates.filter { !$0.isScheduled }.compactMap(\.latest.payeeName).filter { !$0.isEmpty }).sorted()
    }

    /// The unscheduled charges AI named. They move out of the full list, so no charge is listed twice.
    nonisolated static func possible(_ candidates: [SubscriptionCandidate], matching names: Set<String>?) -> [SubscriptionCandidate] {
        guard let names else { return [] }
        return candidates.filter { !$0.isScheduled && names.contains($0.latest.payeeName ?? "") }
    }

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
                            } footer: {
                                Text("Includes all detected recurring charges, such as rent, bills and subscriptions.")
                                    .accessibilityIdentifier("subscriptions.totalScope")
                            }
                        }
                        let names = Self.unscheduledPayeeNames(candidates)
                        if !names.isEmpty {
                            AIReviewSection(
                                feature: .recurringTransactions, header: "Possible recurring transactions", action: "Find recurring transactions",
                                setup: "Set up AI in More → AI Assistant to find recurring transactions without a schedule.",
                                actionID: "recurring.identify", provided: .init(recurringPayees: names),
                                prompt: RecurringAI.prompt, parse: RecurringAI.recurringPayees, result: $likely
                            ) { matches in
                                let found = Self.possible(candidates, matching: matches)
                                if found.isEmpty {
                                    Text("No unscheduled recurring transactions found.")
                                } else {
                                    ForEach(found) { row($0).accessibilityIdentifier("recurring.possible.\($0.id)") }
                                }
                            }
                            .id(names)
                        }
                        let shown = Set(Self.possible(candidates, matching: likely).map(\.id))
                        let rest = candidates.filter { !shown.contains($0.id) }
                        if !rest.isEmpty {
                            Section("All recurring charges") {
                                ForEach(rest) { row($0).accessibilityIdentifier("subscriptions.charge.\($0.id)") }
                            }
                        }
                    }
                    .refreshable { await load() }
                }
            } else {
                ProgressView()
            }
        }
        .navigationTitle("Recurring Charges")
        .onChange(of: aiEnabled) { likely = nil }
        .task(id: store.databaseForLogger.map(ObjectIdentifier.init)) {
            likely = nil
            candidates = nil
            loadError = nil
            await load()
        }
    }

    private func row(_ candidate: SubscriptionCandidate) -> some View {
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
            likely = nil
            candidates = results
            loadError = nil
        } catch {
            guard !Task.isCancelled, database === store.databaseForLogger else { return }
            loadError = error.localizedDescription
        }
    }
}
