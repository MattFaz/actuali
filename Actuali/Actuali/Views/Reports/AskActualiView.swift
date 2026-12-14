import SwiftUI

struct AskActualiView: View {
    @EnvironmentObject private var store: BudgetStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @State private var snapshot: AskActuali.Snapshot?
    @State private var failed = false
    @State private var history: [AskActuali.Answer] = []
    @State private var input = ""
    @State private var invalid = false

    var body: some View {
        NavigationStack {
            Group {
                if snapshot != nil {
                    List {
                        Section {
                            composer
                        } footer: {
                            Text("Read only. Questions stay on this device.")
                        }
                        ForEach(history) { answer in
                            Section {
                                response(answer)
                            } header: {
                                heading(answer.query)
                            }
                            .textCase(nil)
                        }
                    }
                    .onSubmit { submit() }
                } else if failed {
                    ContentUnavailableView("Could not load reports", systemImage: "exclamationmark.triangle")
                } else {
                    ProgressView()
                }
            }
            .navigationTitle("Ask Actuali")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                Button("Done") { dismiss() }
                    .accessibilityIdentifier("askActuali.done")
            }
            .task { await load() }
        }
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                TextField("Question in English", text: $input)
                    .onChange(of: input) { invalid = false }
                    .textFieldStyle(.roundedBorder)
                    .autocorrectionDisabled()
                    .submitLabel(.send)
                    .accessibilityIdentifier("askActuali.question")
                Button("Send", systemImage: "arrow.up.circle.fill") {
                    submit()
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .font(.title)
                .disabled(input.isEmpty)
                .accessibilityIdentifier("askActuali.send")
            }
            if invalid {
                Text("Try a question like “How much did I spend last month?”")
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
        .padding(.vertical, 6)
    }

    private func submit() {
        guard let snapshot else { return }
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let query = AskActuali.parse(value, after: history.first?.query, format: store.numberFormat, currency: store.currencyCode) else {
            invalid = true
            return
        }
        input = ""
        history.insert(snapshot.answer(query), at: 0)
        history = Array(history.prefix(8))
    }

    @ViewBuilder private func heading(_ query: AskActuali) -> some View {
        switch query {
        case .spending(let spending):
            VStack(alignment: .leading) {
                switch spending.filter {
                case .all: Text("Spending")
                case .category(let name): Label(name, systemImage: "folder")
                case .payee(let name): Label(name, systemImage: "storefront")
                }
                if let tag = spending.excluding {
                    Label(tag, systemImage: "minus.circle")
                }
            }
        case .bills: Text("Upcoming bills")
        case .subscriptions: Text("Subscriptions")
        case .afford: Text("Can I afford it?")
        }
    }

    @ViewBuilder private func response(_ answer: AskActuali.Answer) -> some View {
        ForEach(answer.groups.indices, id: \.self) { index in
            let group = answer.groups[index]
            DisclosureGroup {
                if group.sources.isEmpty {
                    Text("No data")
                }
                ForEach(group.sources) { source in
                    LabeledContent {
                        Text(store.displayBalance(source.cents, locale: locale))
                    } label: {
                        Text(source.title)
                        if !source.detail.isEmpty {
                            Text(source.detail)
                        }
                    }
                    .accessibilityIdentifier("askActuali.source.\(source.id)")
                }
            } label: {
                LabeledContent(group.title, value: store.displayBalance(group.cents, locale: locale))
                    .accessibilityIdentifier("askActuali.sources.\(index)")
            }
        }
        switch answer.query {
        case .spending:
            if answer.groups.count == 2 {
                LabeledContent("Change", value: store.displayBalance(answer.result, locale: locale))
            }
            Text("On-budget outflows only. Transfers and refunds are excluded. Names match exactly.").font(.caption)
        case .subscriptions:
            Text("Possible subscriptions include all recurring bills due in the next 30 days.").font(.caption)
            billAssumptions
        case .bills, .afford:
            if case .afford(let cents) = answer.query {
                LabeledContent("Purchase amount", value: store.displayBalance(cents, locale: locale))
                LabeledContent("Estimated balance", value: store.displayBalance(answer.result, locale: locale)).bold()
                Text("Open on-budget balances minus this purchase and bills. Ignores future income, other spending and reserved funds.").font(.caption)
            }
            billAssumptions
        }
    }

    private var billAssumptions: some View {
        Text("Unpaid scheduled outflows for open on-budget accounts over 30 days. Transfers excluded. Amounts may vary.").font(.caption)
    }

    private func load() async {
        guard let database = store.databaseForLogger else { failed = true; return }
        do {
            let today = DayDate.today()
            let rows = try await database.fetchTransactionsForReports()
            try Task.checkCancellation()
            guard store.databaseForLogger === database else { return }
            await store.loadSchedules()
            try Task.checkCancellation()
            guard store.databaseForLogger === database, store.scheduleLoadError == nil, store.schedulesLoaded else {
                failed = true
                return
            }
            var bills: [BillCalendarItem] = []
            var month = DayDate(year: today.year, month: today.month, day: 1)
            while month <= today.adding(days: 29) {
                bills += BillsCalendarEngine.itemsForSchedules(schedules: store.schedules, statuses: store.scheduleStatuses,
                                                               paymentDates: store.schedulePaymentDates, accounts: store.accounts, payees: store.payees,
                                                               categoryGroups: store.categoryGroups, year: month.year, month: month.month, today: today)
                month = month.adding(months: 1)
            }
            snapshot = .init(today: today, transactions: rows, accounts: store.accounts, bills: bills,
                             transfers: Set(store.payees.filter { $0.transferAccountId != nil }.map(\.id)))
        } catch {
            failed = true
        }
    }
}
