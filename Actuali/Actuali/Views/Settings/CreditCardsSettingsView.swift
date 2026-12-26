import SwiftUI

/// View for managing credit card accounts and their monthly billing cycles.
struct CreditCardsSettingsView: View {
    @EnvironmentObject var budgetStore: BudgetStore

    enum CardFilter: String, CaseIterable, Hashable, Sendable {
        case all
        case anyMissing
        case missingLimit
        case missingAnnualFee
        case missingRenewalDate

        var title: String {
            switch self {
            case .all: String(localized: "All Cards")
            case .anyMissing: String(localized: "Missing Info")
            case .missingLimit: String(localized: "No Credit Limit")
            case .missingAnnualFee: String(localized: "Annual Fee Not Set")
            case .missingRenewalDate: String(localized: "No Renewal Date")
            }
        }

        nonisolated func resolved(in options: [(filter: CardFilter, count: Int)]) -> CardFilter {
            options.contains { $0.filter == self } ? self : .all
        }

        nonisolated func matches(_ config: CreditCardConfig?) -> Bool {
            let missingLimit = (config?.limit ?? 0) <= 0
            let missingFee = config?.annualFee == nil
            // "No Annual Fee" (fee 0) means there is no fee renewal to date,
            // so an empty anniversary is complete, not missing.
            let missingRenewal = config?.annualFee != 0 && config?.annualFeeRenewalDate == nil
            return switch self {
            case .all: true
            case .anyMissing: missingLimit || missingFee || missingRenewal
            case .missingLimit: missingLimit
            case .missingAnnualFee: missingFee
            case .missingRenewalDate: missingRenewal
            }
        }
    }

    @State private var cardFilter: CardFilter = .all
    @State private var showingAddSheet = false
    @State private var editingAccountId: String?
    private var configuredCards: [(account: Account, cycle: CreditCardCycle)] {
        let accountsById = Dictionary(uniqueKeysWithValues: budgetStore.accounts.map { ($0.id, $0) })
        return Self.sortedCards(budgetStore.activeCreditCardStatementDays.compactMap { accountId, _ in
            guard let account = accountsById[accountId],
                  let cycle = budgetStore.creditCardCycle(for: accountId) else { return nil }
            return (account: account, cycle: cycle)
        })
    }

    /// Soonest payment first for cards with an unpaid balance; accounts with
    /// zero (or positive/overpaid) balance sort at the very end. The name
    /// tie-break makes this a total order: `daysUntilDue` clamps at 0, so every
    /// past-due card ties there, and the input arrives from a `Dictionary` whose
    /// order is reseeded per launch. `today` is sampled once rather than per
    /// comparison so the ordering can't change underneath `sorted` at midnight.
    nonisolated static func sortedCards(
        _ cards: [(account: Account, cycle: CreditCardCycle)],
        today: DayDate = .today()
    ) -> [(account: Account, cycle: CreditCardCycle)] {
        cards.sorted {
            let zero0 = $0.account.balance >= 0 ? 1 : 0
            let zero1 = $1.account.balance >= 0 ? 1 : 0
            return (zero0, $0.cycle.daysUntilDue(for: today), $0.account.name)
                < (zero1, $1.cycle.daysUntilDue(for: today), $1.account.name)
        }
    }

    nonisolated static func availableFilterOptions(
        for cards: [(account: Account, cycle: CreditCardCycle)],
        configs: [String: CreditCardConfig]
    ) -> [(filter: CardFilter, count: Int)] {
        let pending = CardFilter.allCases
            .filter { $0 != .all }
            .compactMap { filter -> (filter: CardFilter, count: Int)? in
                let count = cards.count { filter.matches(configs[$0.account.id]) }
                return count > 0 ? (filter, count) : nil
            }
        guard !pending.isEmpty else { return [] }
        return [(.all, cards.count)] + pending
    }

    nonisolated static func filteredCards(
        _ cards: [(account: Account, cycle: CreditCardCycle)],
        configs: [String: CreditCardConfig],
        filter: CardFilter
    ) -> [(account: Account, cycle: CreditCardCycle)] {
        guard filter != .all else { return cards }
        return cards.filter { filter.matches(configs[$0.account.id]) }
    }

    /// Formats a day-of-month picker option. Day 31 clarifies that shorter
    /// months clamp to their final day (e.g. Apple Card statements, GH #716).
    nonisolated static func dayOptionLabel(_ day: Int, locale: Locale = .current, bundle: Bundle = .main) -> String {
        let ordinal = ScheduleDescription.ordinal(day, locale: locale)
        guard day == 31 else { return ordinal }
        return ReportStrings.format("%@ (Last day of month)", ordinal, locale: locale, bundle: bundle)
    }

    private var unconfiguredAccounts: [Account] {
        let configuredIds = Set(budgetStore.creditCardStatementDays.keys)
        return budgetStore.accounts
            .filter { !$0.closed && !configuredIds.contains($0.id) }
            .sorted { ($0.type == .credit ? 0 : 1, $0.name) < ($1.type == .credit ? 0 : 1, $1.name) }
    }

    var body: some View {
        let allCards = configuredCards
        let filterOptions = Self.availableFilterOptions(
            for: allCards,
            configs: budgetStore.creditCardConfigs
        )
        let activeFilter = cardFilter.resolved(in: filterOptions)

        List {
            Section(String(localized: "Configured Credit Cards")) {
                if allCards.isEmpty {
                    Text(String(localized: "Mark accounts as credit cards and track their monthly billing cycles, cycle spend, and upcoming payment due dates."))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    // Bound once so the delete closure indexes the exact array
                    // the rows were built from. The sort key is a day count, so
                    // recomputing it inside the closure could reorder the list
                    // out from under a swipe that started before midnight.
                    let cards = Self.filteredCards(
                        allCards,
                        configs: budgetStore.creditCardConfigs,
                        filter: activeFilter
                    )
                    let detached = budgetStore.syncDetachedByRestore
                    ForEach(cards, id: \.account.id) { item in
                        Button {
                            editingAccountId = item.account.id
                        } label: {
                            CreditCardCycleRow(account: item.account, cycle: item.cycle)
                        }
                        .buttonStyle(.plain)
                        .disabled(detached)
                    }
                    .onDelete { offsets in
                        for accountId in offsets.map({ cards[$0].account.id }) {
                            Task {
                                await budgetStore.setCreditCard(
                                    accountId: accountId,
                                    statementDay: nil,
                                    limit: nil
                                )
                            }
                        }
                    }
                    .deleteDisabled(detached)
                }
            }

            if budgetStore.syncDetachedByRestore {
                Section {
                    Text(String(localized: "Credit card settings sync with your budget. Re-download this budget to change them."))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } else if !unconfiguredAccounts.isEmpty {
                Section {
                    Button {
                        showingAddSheet = true
                    } label: {
                        Label(String(localized: "Add Credit Card"), systemImage: "plus")
                    }
                }
            }
        }
        .navigationTitle(String(localized: "Credit Cards"))
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: activeFilter) {
            // Don't revive a cleared filter when another card later matches it.
            cardFilter = activeFilter
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if !filterOptions.isEmpty {
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        ForEach(filterOptions, id: \.filter) { option in
                            let isSelected = activeFilter == option.filter
                            Button {
                                cardFilter = option.filter
                            } label: {
                                Text(verbatim: "\(option.filter.title) (\(option.count))")
                                    .filterChip(isSelected: isSelected)
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("creditCards.filter.\(option.filter.rawValue)")
                            .accessibilityAddTraits(isSelected ? .isSelected : [])
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                }
                .scrollIndicators(.hidden)
                .background(Color(.systemGroupedBackground))
            }
        }
        .sheet(isPresented: $showingAddSheet) {
            CreditCardEditorSheet(mode: .add(unconfiguredAccounts: unconfiguredAccounts))
        }
        .sheet(isPresented: Binding(
            get: { editingAccountId != nil },
            set: {
                if !$0 {
                    editingAccountId = nil
                }
            }
        )) {
            if let accountId = editingAccountId, let config = budgetStore.creditCardConfigs[accountId] {
                CreditCardEditorSheet(mode: .edit(accountId: accountId, config: config))
            }
        }
    }
}

/// Shared sheet for adding or editing a credit card's billing cycle, limit, and
/// annual fee settings from either Settings → Credit Cards or an account's menu.
struct CreditCardEditorSheet: View {
    enum Mode {
        case add(unconfiguredAccounts: [Account])
        case edit(accountId: String, config: CreditCardConfig)
    }

    enum DueDateMode: CaseIterable, Hashable {
        case daysAfter, dayOfMonth

        var title: String {
            switch self {
            case .daysAfter: String(localized: "Days After")
            case .dayOfMonth: String(localized: "Day of Month")
            }
        }
    }

    enum AnnualFeeMode: CaseIterable, Hashable {
        case notSet, noFee, amount

        var title: String {
            switch self {
            case .notSet: String(localized: "Not Set")
            case .noFee: String(localized: "No Annual Fee")
            case .amount: String(localized: "Annual Fee")
            }
        }
    }

    @EnvironmentObject private var budgetStore: BudgetStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale

    private let isEditing: Bool
    private let unconfiguredAccounts: [Account]

    @State private var selectedAccountId: String
    @State private var selectedStatementDay: Int
    @State private var selectedDueMode: DueDateMode
    @State private var selectedDueOffset: Int
    @State private var selectedDueDay: Int
    /// Dot-decimal amount as typed, the format `AmountInputField` binds to.
    /// Empty means "no limit set".
    @State private var selectedLimitText: String
    @State private var selectedAnnualFeeMode: AnnualFeeMode
    @State private var selectedAnnualFeeText: String
    @State private var hasRenewalDate: Bool
    @State private var selectedRenewalDate: Date
    @State private var addAnnualFeeToSchedules: Bool

    /// Annual fee field values for a stored card. A nil fee means "Not Set",
    /// a zero fee means "No Annual Fee".
    nonisolated static func annualFeeFields(_ config: CreditCardConfig) -> (mode: AnnualFeeMode, text: String) {
        guard let fee = config.annualFee else { return (.notSet, "") }
        return fee == 0 ? (.noFee, "") : (.amount, decimalText(cents: fee))
    }

    /// Credit limit as `AmountInputField` takes it. A zero limit reads as unset.
    nonisolated static func limitText(_ config: CreditCardConfig) -> String {
        config.limit.flatMap { $0 != 0 ? decimalText(cents: $0) : nil } ?? ""
    }

    /// Converts a stored `YYYYMMDD` renewal date back to a calendar date.
    nonisolated static func renewalDate(_ config: CreditCardConfig, calendar: Calendar = .current) -> Date? {
        guard let renewalInt = config.annualFeeRenewalDate,
              let dayDate = DayDate(yyyymmdd: renewalInt) else { return nil }
        return calendar.date(from: DateComponents(year: dayDate.year, month: dayDate.month, day: dayDate.day))
    }

    init(mode: Mode) {
        switch mode {
        case .add(let unconfiguredAccounts):
            isEditing = false
            self.unconfiguredAccounts = unconfiguredAccounts
            _selectedAccountId = State(initialValue: unconfiguredAccounts.first?.id ?? "")
            _selectedStatementDay = State(initialValue: 15)
            _selectedDueMode = State(initialValue: .daysAfter)
            _selectedDueOffset = State(initialValue: CreditCardCycle.defaultDueOffsetDays)
            _selectedDueDay = State(initialValue: 1)
            _selectedLimitText = State(initialValue: "")
            _selectedAnnualFeeMode = State(initialValue: .notSet)
            _selectedAnnualFeeText = State(initialValue: "")
            _hasRenewalDate = State(initialValue: false)
            _selectedRenewalDate = State(initialValue: Date())
            _addAnnualFeeToSchedules = State(initialValue: false)
        case .edit(let accountId, let config):
            isEditing = true
            unconfiguredAccounts = []
            _selectedAccountId = State(initialValue: accountId)
            _selectedStatementDay = State(initialValue: config.statementDay)
            switch config.paymentDue {
            case .daysAfter(let days):
                _selectedDueMode = State(initialValue: .daysAfter)
                _selectedDueOffset = State(initialValue: days)
                _selectedDueDay = State(initialValue: 1)
            case .dayOfMonth(let day):
                _selectedDueMode = State(initialValue: .dayOfMonth)
                _selectedDueDay = State(initialValue: day)
                _selectedDueOffset = State(initialValue: CreditCardCycle.defaultDueOffsetDays)
            }
            _selectedLimitText = State(initialValue: Self.limitText(config))
            let fee = Self.annualFeeFields(config)
            _selectedAnnualFeeMode = State(initialValue: fee.mode)
            _selectedAnnualFeeText = State(initialValue: fee.text)
            if let date = Self.renewalDate(config) {
                _hasRenewalDate = State(initialValue: true)
                _selectedRenewalDate = State(initialValue: date)
            } else {
                _hasRenewalDate = State(initialValue: false)
                _selectedRenewalDate = State(initialValue: Date())
            }
            _addAnnualFeeToSchedules = State(initialValue: config.annualFeeScheduleId != nil)
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if isEditing {
                        if let account = budgetStore.accounts.first(where: { $0.id == selectedAccountId }) {
                            LabeledContent(String(localized: "Account"), value: account.name)
                        }
                    } else {
                        Picker(String(localized: "Account"), selection: $selectedAccountId) {
                            ForEach(unconfiguredAccounts) { account in
                                Text(account.name).tag(account.id)
                            }
                        }
                    }

                    Picker(String(localized: "Statement Closing Day"), selection: $selectedStatementDay) {
                        ForEach(1...31, id: \.self) { day in
                            Text(CreditCardsSettingsView.dayOptionLabel(day, locale: locale)).tag(day)
                        }
                    }

                    Picker(String(localized: "Payment Due"), selection: $selectedDueMode) {
                        ForEach(DueDateMode.allCases, id: \.self) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)

                    if selectedDueMode == .daysAfter {
                        Picker(String(localized: "Payment Due After"), selection: $selectedDueOffset) {
                            ForEach(1...CreditCardCycle.maxDueOffsetDays, id: \.self) { days in
                                Text(days == 1 ? String(localized: "1 Day") : String(format: String(localized: "%lld days"), Int64(days))).tag(days)
                            }
                        }
                    } else {
                        Picker(String(localized: "Payment Due Day"), selection: $selectedDueDay) {
                            ForEach(1...31, id: \.self) { day in
                                Text(CreditCardsSettingsView.dayOptionLabel(day, locale: locale)).tag(day)
                            }
                        }
                    }

                    HStack {
                        Text(String(localized: "Credit Limit"))
                        Spacer()
                        AmountInputField(
                            text: $selectedLimitText,
                            conventionalAmountEntry: budgetStore.conventionalAmountEntry,
                            alignment: .right
                        )
                    }
                } header: {
                    Text(String(localized: "Card Details"))
                } footer: {
                    Text(String(localized: "The payment due date is either a set number of days after the statement closes, or a fixed day of the month. Your issuer sets it — check a recent statement, as it varies by card and country.\n\nA credit limit shows available credit on the account. Leave it empty to skip."))
                }

                Section {
                    Picker(String(localized: "Annual Fee"), selection: $selectedAnnualFeeMode) {
                        ForEach(AnnualFeeMode.allCases, id: \.self) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    .accessibilityIdentifier("creditCard.annualFee.mode")
                    if selectedAnnualFeeMode == .amount {
                        HStack {
                            Text(String(localized: "Fee Amount"))
                            Spacer()
                            AmountInputField(
                                text: $selectedAnnualFeeText,
                                conventionalAmountEntry: budgetStore.conventionalAmountEntry,
                                alignment: .right
                            )
                            .accessibilityIdentifier("creditCard.annualFee.amount")
                        }
                    }

                    Toggle(String(localized: "Renewal Date"), isOn: $hasRenewalDate)
                        .accessibilityIdentifier("creditCard.annualFee.hasDate")
                    if hasRenewalDate {
                        DatePicker(
                            String(localized: "Card Anniversary"),
                            selection: $selectedRenewalDate,
                            displayedComponents: .date
                        )
                        .accessibilityIdentifier("creditCard.annualFee.date")
                    }

                    if selectedAnnualFeeMode == .amount, hasRenewalDate {
                        Toggle(String(localized: "Add to Scheduled Transactions"), isOn: $addAnnualFeeToSchedules)
                            .accessibilityIdentifier("creditCard.annualFee.schedule")
                    }
                } header: {
                    Text(String(localized: "Annual Fee & Anniversary"))
                } footer: {
                    Text(String(localized: "Choose No Annual Fee for lifetime-free cards. Set a renewal date to get a 30-day reminder before the anniversary, and optionally add it to Scheduled Transactions to post automatically."))
                }

                if isEditing {
                    Section {
                        Button(String(localized: "Remove Credit Card Tracking"), role: .destructive) {
                            Task {
                                await budgetStore.setCreditCard(
                                    accountId: selectedAccountId,
                                    statementDay: nil,
                                    limit: nil
                                )
                            }
                            dismiss()
                        }
                    }
                }
            }
            .navigationTitle(isEditing ? String(localized: "Edit Card") : String(localized: "Add Credit Card"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "Cancel")) {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "Save")) {
                        Task {
                            let paymentDue: CreditCardCycle.PaymentDue = (selectedDueMode == .dayOfMonth)
                                ? .dayOfMonth(selectedDueDay)
                                : .daysAfter(selectedDueOffset)
                            let annualFee: Int? = switch selectedAnnualFeeMode {
                            case .notSet: nil
                            case .noFee: 0
                            case .amount: enteredAnnualFeeCents
                            }
                            let renewalDate: Int? = hasRenewalDate
                                ? DayDate.today(calendar: .current, now: selectedRenewalDate).yyyymmdd
                                : nil
                            await budgetStore.setCreditCard(
                                accountId: selectedAccountId,
                                statementDay: selectedStatementDay,
                                paymentDue: paymentDue,
                                limit: enteredLimitCents,
                                annualFee: annualFee,
                                annualFeeRenewalDate: renewalDate,
                                addToSchedules: selectedAnnualFeeMode == .amount && hasRenewalDate && addAnnualFeeToSchedules
                            )
                        }
                        dismiss()
                    }
                    .disabled(selectedAccountId.isEmpty || (selectedAnnualFeeMode == .amount && enteredAnnualFeeCents == nil))
                }
            }
        }
    }

    /// A blank limit clears it. A selected fee requires a positive amount.
    private var enteredLimitCents: Int? {
        Self.positiveCents(from: selectedLimitText)
    }

    private var enteredAnnualFeeCents: Int? {
        Self.positiveCents(from: selectedAnnualFeeText)
    }

    private nonisolated static func positiveCents(from text: String) -> Int? {
        guard let dollars = AmountParser.parse(text),
              let cents = Transaction.cents(fromDollars: dollars),
              cents > 0 else { return nil }
        return cents
    }

    private nonisolated static func decimalText(cents: Int) -> String {
        String(format: "%.2f", Double(cents) / 100.0)
    }
}

/// Compact card row: name + balance on top, spend + due pill on bottom.
/// Rendered as a plain list row (system section background) so the screen
/// matches the Clean budget view's grid (GH #453); urgency color lives in
/// the due pill, not a per-row background.
struct CreditCardCycleRow: View {
    @EnvironmentObject var budgetStore: BudgetStore
    let account: Account
    let cycle: CreditCardCycle

    @State private var cycleSpend: Int = 0

    private var cycleRange: (start: DayDate, end: DayDate) {
        cycle.cycleRange()
    }

    /// Urgency color: red ≤3d, orange ≤7d, yellow otherwise. Used behind the
    /// pill — the pill's own text stays `.primary`, because system yellow on a
    /// light background is about 1.4:1 and unreadable at caption size.
    nonisolated static func urgencyColor(days: Int) -> Color {
        if days <= 3 {
            return .red
        }
        if days <= 7 {
            return .orange
        }
        return .yellow
    }

    private var dueColor: Color {
        Self.urgencyColor(days: cycle.daysUntilDue(dueDate: statementDue?.dueDate))
    }

    private var statementDue: CreditCardCycle.StatementDue? {
        guard let dues = budgetStore.creditCardStatementDues[account.id] else { return nil }
        return CreditCardCycle.pendingStatementDue(in: dues)
    }

    private var isPaid: Bool {
        statementDue?.isPaid ?? false
    }

    private var isPending: Bool {
        statementDue?.isPending ?? false
    }

    /// Pill text and its VoiceOver twin. The short form drives the pill; the
    /// long form keeps the calendar date the pill drops (GH #535).
    private func dueText(short: Bool) -> String {
        if isPaid {
            return String(localized: "Paid")
        }
        if isPending {
            return String(localized: "Pending")
        }
        let summary = short
            ? cycle.dueShortSummary(dueDate: statementDue?.dueDate)
            : cycle.dueSummary(dueDate: statementDue?.dueDate)
        guard let due = statementDue else { return summary }
        return CreditCardCycle.duePillText(
            amount: budgetStore.displayBalance(due.remainingDue),
            summary: summary,
            remainingDue: due.remainingDue
        )
    }

    private func renewalNoticeText(for renewal: CreditCardCycle.FeeRenewal) -> String {
        if let fee = renewal.fee, fee > 0 {
            let formatted = budgetStore.displayBalance(fee)
            return renewal.daysUntil == 0
                ? String(format: String(localized: "Annual fee %@ renews today"), formatted)
                : String(format: String(localized: "Annual fee %1$@ renews in %2$lldd"), formatted, Int64(renewal.daysUntil))
        }
        return renewal.daysUntil == 0
            ? String(localized: "Card anniversary today")
            : String(format: String(localized: "Card anniversary in %lldd"), Int64(renewal.daysUntil))
    }

    private var rowAccessibilityLabel: String {
        let base = String(
            format: String(localized: "%@, balance %@, cycle spend %@, %@"),
            account.name,
            budgetStore.displayBalance(account.balance),
            budgetStore.displayBalance(cycleSpend),
            dueText(short: false)
        )
        guard let renewalNotice else { return base }
        return "\(base), \(renewalNotice)"
    }

    private var renewalNotice: String? {
        guard let config = budgetStore.creditCardConfigs[account.id] else { return nil }
        return CreditCardCycle.upcomingFeeRenewal(
            fee: config.annualFee, renewalDate: config.annualFeeRenewalDate
        ).map(renewalNoticeText(for:))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            // Row 1: name + balance
            HStack(alignment: .firstTextBaseline) {
                Text(account.name)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Spacer()
                Text(budgetStore.displayBalance(account.balance))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(balanceColor(for: account.balance, accent: budgetStore.accent))
            }

            // Row 2: cycle spend + days left + due pill
            HStack {
                Text(String(format: String(localized: "Spend %@ · %lldd left"), budgetStore.displayBalance(cycleSpend), Int64(cycle.daysRemainingInCycle())))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Text(dueText(short: true))
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background((isPaid ? Color.green : isPending ? Color.orange : dueColor).opacity(0.22), in: .capsule)
                    // The pill is the actionable half of this line, so the
                    // spend text takes the squeeze at large Dynamic Type sizes.
                    .fixedSize()
            }

            if let renewalNotice {
                Text(renewalNotice)
                    .font(.caption2)
                    .foregroundStyle(.orange)
            }
        }
        .padding(.vertical, 2)
        // One element per card, worded like AccountDetailView's billing cycle
        // header — the long form carries the date the pill drops.
        .accessibilityElement(children: .combine)
        .accessibilityLabel(rowAccessibilityLabel)
        // dataVersion is in the key so a transaction landing while this screen
        // is open refreshes the spend, the way AccountDetailView's reload does.
        .task(id: [cycle.statementDay, budgetStore.dataVersion]) {
            cycleSpend = await budgetStore.fetchCycleSpend(
                accountId: account.id,
                start: cycleRange.start,
                end: cycleRange.end
            )
        }
    }
}

#Preview {
    NavigationStack {
        CreditCardsSettingsView()
            .environmentObject(BudgetStore.previewInstance())
    }
}
