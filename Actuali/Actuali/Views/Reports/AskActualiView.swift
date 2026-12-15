import SwiftUI

struct AskActualiView: View {
    @EnvironmentObject private var store: BudgetStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @State private var snapshot: AskActuali.Snapshot?
    @State private var failed = false
    @State private var history: [AskActuali.Answer] = []
    @FocusState private var questionFocused: Bool
    @State private var input = ""
    @State private var error: String?
    @State private var provider: LLMProvider?
    @State private var confirming = false
    @State private var asking = false

    private var providerName: String {
        provider.map { LLMSettings().recipientName(for: $0) } ?? ""
    }

    private var disclosure: String {
        guard let provider else { return String(localized: "AI unavailable. Basic questions only. Check More → AI Assistant.") }
        return LLMSettings().recipientName(for: provider) + " · " + AIFeature.askActuali.note
    }

    var body: some View {
        NavigationStack {
            Group {
                if snapshot != nil {
                    VStack(spacing: 0) {
                        composer
                            .padding(.horizontal)
                        Text(verbatim: disclosure)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .padding(.bottom, 8)
                        List {
                            ForEach(history) { answer in
                                Section {
                                    response(answer)
                                } header: {
                                    heading(answer.query)
                                }
                                .textCase(nil)
                            }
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
            .task(id: store.currentBudgetId) {
                history = []
                snapshot = nil
                input = ""
                asking = false
                confirming = false
                error = nil
                failed = false
                let settings = LLMSettings()
                provider = settings.isConfigured ? settings.provider : nil
                await load()
            }
            .task(id: asking) {
                if asking, let provider {
                    await interpret(using: provider)
                }
            }
            .alert(String(localized: "Send to \(providerName)"), isPresented: $confirming) {
                Button("Cancel", role: .cancel) {}
                Button("Send") {
                    guard let provider, LLMSettings().provider == provider else { return }
                    LLMSettings().recordConsent(to: provider)
                    asking = true
                }
            } message: {
                Text(verbatim: AIFeature.askActuali.note + "\n\n" + String(localized: "\(providerName)'s own privacy policy applies to what it receives."))
            }
        }
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                TextField("Question in English", text: $input)
                    .focused($questionFocused)
                    .onAppear { questionFocused = true }
                    .onChange(of: input) { error = nil }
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
            .disabled(asking)
            if asking {
                ProgressView()
            }
            if let error {
                Text(verbatim: error)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
        .padding(.vertical, 6)
    }

    private func submit() {
        guard !asking else { return }
        guard let value = AskActuali.validQuestion(input) else {
            error = String(localized: "Enter a question of up to 200 characters.")
            return
        }
        error = nil
        if let provider {
            if LLMSettings().hasConsented(to: provider) {
                asking = true
            } else {
                confirming = true
            }
        } else {
            show(AskActuali.parse(value, after: history.first?.query, format: store.numberFormat,
                                  currency: store.currencyCode, categoryNames: categoryNames))
        }
    }

    private var categoryNames: [String] {
        store.categoryGroups.flatMap(\.categories).map(\.name)
    }

    private func interpret(using provider: LLMProvider) async {
        defer {
            if !Task.isCancelled {
                asking = false
            }
        }
        let settings = LLMSettings()
        let budget = store.currentBudgetId
        let feature = AIFeature.askActuali
        do {
            guard let question = AskActuali.validQuestion(input), settings.provider == provider, settings.hasConsented(to: provider) else { throw LLMError.invalidResponse }
            let context = AIContext(access: settings.access(for: feature, provider: provider),
                                    provided: .init(question: question), budget: store)
            let client = try settings.makeClient(for: feature, provider: provider)
            try Task.checkCancellation()
            let reply = try await client.complete(AskActualiAI.prompt(context))
            LLMUsageLog(feature: feature, provider: provider).record(reply.usage, uses: 1)
            guard !Task.isCancelled, budget == store.currentBudgetId, asking, settings.provider == provider else { return }
            show(AskActualiAI.query(reply.text, question: context.question, after: history.first?.query,
                                    format: store.numberFormat, currency: store.currencyCode, categories: categoryNames,
                                    payees: store.payees.map(\.name)))
        } catch {
            guard !Task.isCancelled else { return }
            self.error = error.localizedDescription
        }
    }

    private func show(_ query: AskActuali?) {
        guard let snapshot, let query else {
            error = String(localized: "Try a question like “How much did I spend last month?”")
            return
        }
        questionFocused = false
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
                             transfers: Set(store.payees.filter { $0.transferAccountId != nil }.map(\.id)), monthStartRule: store.monthStartRule)
        } catch {
            failed = true
        }
    }
}
