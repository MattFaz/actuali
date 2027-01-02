import SwiftUI

struct SubscriptionsReportView: View {
    @EnvironmentObject private var store: BudgetStore
    @State private var candidates: [SubscriptionCandidate]?
    @State private var loadError: String?
    @State private var creating: String?
    @State private var createError: String?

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
                        let scheduled = candidates.filter(\.isScheduled)
                        if !scheduled.isEmpty {
                            Section("Scheduled recurring charges") {
                                ForEach(scheduled) { row($0, id: "subscriptions.charge.\($0.id)") }
                            }
                        }
                        let identified = candidates.filter { !$0.isScheduled }
                        if !identified.isEmpty {
                            Section {
                                ForEach(identified) { candidate in
                                    row(candidate, id: "recurring.identified.\(candidate.id)") {
                                        Button("Create Schedule", systemImage: "calendar.badge.plus") {
                                            Task { await createSchedule(for: candidate) }
                                        }
                                        .disabled(creating != nil)
                                    }
                                }
                            } header: {
                                Text("Identified recurring charges")
                            } footer: {
                                Text("These repeat but have no schedule. Expand one to create a schedule for it.")
                            }
                        }
                    }
                    .refreshable { await load() }
                }
            } else {
                ProgressView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Recurring Charges")
        .alert("Couldn't Create Schedule", isPresented: Binding(get: { createError != nil }, set: {
            if !$0 {
                createError = nil
            }
        })) {
            Button("OK") {}
        } message: {
            Text(createError ?? "")
        }
        .task(id: store.databaseForLogger.map(ObjectIdentifier.init)) {
            candidates = nil
            loadError = nil
            await load()
        }
    }

    private func row(_ candidate: SubscriptionCandidate, id: String, @ViewBuilder action: () -> some View = { EmptyView() }) -> some View {
        let action = action()
        return DisclosureGroup {
            ForEach(candidate.charges) { charge in
                LabeledContent(charge.dateFormatted, value: store.displayBalance(-charge.amount))
            }
            action
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                LabeledContent(candidate.latest.payeeName ?? String(localized: "Unknown payee"),
                               value: store.displayBalance(candidate.monthlyCost))
                if let account = store.accounts.first(where: { $0.id == candidate.latest.accountId }) {
                    Text(account.name)
                }
                frequency(candidate.cadence)
                    .foregroundStyle(.secondary)
                change(candidate.monthlyChange)
            }
        }
        .accessibilityIdentifier(id)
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

    private func createSchedule(for candidate: SubscriptionCandidate) async {
        creating = candidate.id
        defer { creating = nil }
        do {
            _ = try await store.createSchedules([candidate.scheduleFields])
            await load()
        } catch {
            createError = error.localizedDescription
        }
    }
}
