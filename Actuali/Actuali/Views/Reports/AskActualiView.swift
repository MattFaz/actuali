import SwiftUI

struct AskActualiView: View {
    @EnvironmentObject private var store: BudgetStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @State private var snapshot: AskActuali.Snapshot?
    @State private var failed = false
    private struct Turn: Identifiable {
        let id = UUID()
        let question: String
        enum Answer {
            case local(AskActuali.Answer)
            case generated(String, sources: [Transaction], range: String, spent: Int)
        }

        let answer: Answer

        var query: AskActuali? {
            guard case .local(let result) = answer else { return nil }
            return result.query
        }
    }

    @State private var turns: [Turn] = []
    @State private var approved: AIDataAccess?
    @FocusState private var questionFocused: Bool
    @State private var input = ""
    @State private var error: String?
    @State private var provider: LLMProvider?
    @State private var confirming = false
    @State private var asking = false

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
                            .padding(.horizontal)
                            .padding(.bottom, 8)
                        List {
                            if turns.isEmpty, provider != nil {
                                Text("Ask about spending, bills, goals or savings.").foregroundStyle(.secondary)
                            }
                            ForEach(turns) { turn in
                                switch turn.answer {
                                case .local(let answer):
                                    Section {
                                        response(answer)
                                    } header: {
                                        heading(answer.query)
                                    }
                                    .textCase(nil)
                                case .generated(let answer, let sources, let range, let spent):
                                    Section {
                                        Text(verbatim: answer)
                                            .textSelection(.enabled)
                                            .accessibilityIdentifier("askActuali.answer")
                                        if !sources.isEmpty {
                                            DisclosureGroup {
                                                ForEach(sources) { row in
                                                    LabeledContent {
                                                        Text(store.displayBalance(-row.amount, locale: locale))
                                                    } label: {
                                                        Text(verbatim: row.payeeName ?? String(localized: "No payee"))
                                                        Text(verbatim: [row.dateFormatted, row.categoryName].compactMap(\.self).joined(separator: " · "))
                                                    }
                                                }
                                            } label: {
                                                VStack(alignment: .leading) {
                                                    LabeledContent("Spending", value: store.displayBalance(spent, locale: locale))
                                                    Text(verbatim: range).font(.caption)
                                                }
                                            }
                                            .accessibilityIdentifier("askActuali.lookupSources")
                                        }
                                    } header: {
                                        Text(verbatim: turn.question)
                                    }
                                    .textCase(nil)
                                }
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
                turns = []
                approved = nil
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
            .sheet(isPresented: $confirming) {
                if let provider {
                    ReportConsentView(feature: .askActuali, provider: provider) { access in
                        approved = access
                        asking = true
                    }
                }
            }
        }
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                TextField("Ask a question", text: $input)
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
        if let total = AskActuali.monthlyTotal(value) {
            show(total)
        } else if let provider {
            if approved == LLMSettings().access(for: .askActuali, provider: provider), LLMSettings().hasConsented(to: provider) {
                asking = true
            } else {
                confirming = true
            }
        } else {
            show(AskActuali.parse(value, after: turns.first?.query, format: store.numberFormat,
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
            let access = settings.access(for: feature, provider: provider)
            guard approved == access, let snapshot else { throw LLMError.invalidResponse }
            let client = try settings.makeClient(for: feature, provider: provider)
            let log = LLMUsageLog(feature: feature, provider: provider)
            let prior = access.allows(.recentQuestions) ? turns.prefix(3).reversed().map(\.question) : []
            let provided = AIProvided(question: question)
            func send(_ prompt: AIPrompt, uses: Int) async throws -> String {
                try Task.checkCancellation()
                guard asking, budget == store.currentBudgetId, settings.enabledProvider == provider,
                      settings.hasConsented(to: provider), settings.access(for: feature, provider: provider) == access else { throw CancellationError() }
                let reply = try await client.completeReport(prompt, provider: provider)
                log.record(reply.usage, uses: uses)
                try Task.checkCancellation()
                guard budget == store.currentBudgetId, settings.provider == provider else { throw CancellationError() }
                return reply.text
            }
            if !access.allowsReportData {
                let context = AIContext(access: access, provided: provided, budget: store)
                let reply = try await send(AskActualiAI.prompt(context), uses: 1)
                show(AskActualiAI.query(reply, question: question, after: turns.first?.query,
                                        format: store.numberFormat, currency: store.currencyCode, categories: categoryNames,
                                        payees: store.payees.map(\.name)))
                return
            }
            let currency = store.currencyCode
            var initial = try await snapshot.report(for: ReportLookup(), access: access, currency: currency, questions: prior)
            initial.planning = true
            let plan = AIContext(access: access, provided: provided, budget: store, report: initial)
            let raw = try await send(AskActualiAI.lookupPrompt(plan, today: snapshot.today), uses: 1)
            let lookup = try? JSONDecoder().decode(ReportLookup.self, from: Data(raw.utf8))
            let selected: AIReport? = if let lookup {
                try? await snapshot.report(for: lookup, access: access, currency: currency, questions: prior)
            } else {
                nil
            }
            let scope = selected == nil ? ReportLookup() : lookup ?? ReportLookup()
            let dates = scope.periods(today: snapshot.today, rule: snapshot.monthStartRule)?.first
            var report = selected ?? initial
            report.planning = false
            if selected == nil {
                report = AIReport(currency: currency, period: "Default comparison only. Requested lookup unavailable. Clarify the scope. " + initial.period,
                                  current: initial.current, previous: initial.previous, questions: prior)
            } else if scope.includePlanning {
                let month = String((dates?.upperBound ?? snapshot.today).iso.prefix(7))
                report = try await store.aiReport(report, access: access, month: month,
                                                  today: snapshot.today, transactions: snapshot.transactions)
            }
            let context = AIContext(access: access, provided: provided, budget: store, report: report)
            let reply = try await send(AskActualiAI.answerPrompt(context, locale: locale), uses: 0)
            let range = dates.map { "\($0.lowerBound.displayText) – \($0.upperBound.displayText)" } ?? ""
            let spending = report.spending
            try append(.generated(AskActualiAI.answer(reply), sources: spending.current, range: range, spent: spending.amount))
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
        append(.local(snapshot.answer(query)))
    }

    private func append(_ answer: Turn.Answer) {
        turns.insert(Turn(question: input.trimmingCharacters(in: .whitespacesAndNewlines), answer: answer), at: 0)
        turns = Array(turns.prefix(8))
        questionFocused = false
        input = ""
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
            guard store.databaseForLogger === database else { return }
            let bills = try store.reportBills(today: today)
            snapshot = .init(today: today, transactions: rows, accounts: store.accounts, bills: bills,
                             transfers: Set(store.payees.filter { $0.transferAccountId != nil }.map(\.id)), monthStartRule: store.monthStartRule)
        } catch {
            failed = true
        }
    }
}
