import SwiftUI
import UIKit

struct AccountDetailView: View {
    @EnvironmentObject var budgetStore: BudgetStore
    let account: Account

    @State private var pager: TransactionPager?
    /// Which account `pager` was built for. The iPad split layout reuses one
    /// instance of this view across selections, so the account can change
    /// under state that was scoped to the previous one.
    @State private var pagerAccountId: String?
    @State private var breakdown: AccountBalanceBreakdown?
    @State private var showingBreakdown = false
    @State private var showingBillingCycle = false
    @State private var showingCreditCardEditor = false
    @State private var showingLoanDetails = false
    @State private var showingLoanEditor = false
    @State private var showingLoanPlanner = false
    @State private var showingLoanPayment = false
    @State private var pairingLoanCategory = false
    @State private var showingLoanAutomations = false
    @State private var showingDepositDetails = false
    @State private var showingDepositEditor = false
    /// The paired category's estimated monthly contribution, read through
    /// the automations editor's own dry run so the two agree.
    @State private var loanTarget: Int?
    /// Everything paid into the loan, read from the database rather than the
    /// paged transaction list, which only holds a window of the history.
    @State private var loanTotalPaid: Int?
    @State private var searchText = ""
    @State private var isTransactionSearchActive = false
    @FocusState private var isTransactionSearchFocused: Bool
    /// Drive the sheet with Quick Add's zoom source. With a separate presentation
    /// flag, the sheet could build before the source reached it.
    @Namespace private var addTransactionNamespace
    @State private var addTransactionSource: AddTransactionSource?
    @State private var showingReconcile = false
    @State private var showingStatementReconcile = false
    @State private var reconciliationTarget: Int?
    @State private var showingWalletImport = false
    @State private var showingUnlinkConfirmation = false
    @State private var unlinkErrorMessage: String?
    @State private var editingTransaction: Transaction?
    /// The account's note (GH #198). Starts `.unsupported` so the menu item
    /// stays hidden until the read confirms this file can store notes.
    @State private var note: EntityNote = .unsupported
    @State private var editingNote = false
    @AppStorage("accountsHideNotes") private var hideNotes = false
    @State private var isSelecting = false
    @State private var selectedTransactionIds: Set<String> = []
    @State private var cycleSpend: Int = 0
    @AppStorage("showUpcomingScheduledTransactions") private var showUpcomingSchedules = true
    @State private var loadedFullHistory = false
    /// What the last `.task` run saw, so only a changed query debounces: a
    /// data-version bump mid-search must not wait on the typing delay.
    @State private var previousSearchText = ""
    @State private var recentStatements: [CreditCardCycle.StatementRecord] = []
    @State private var selectedStatement: CreditCardCycle.StatementRecord? = nil

    /// Everything that invalidates the loaded page, so one `.task(id:)` is the
    /// only reload path. The account is in the key because the iPad split
    /// layout reuses this view across selections; `dataVersion` covers every
    /// mutation (row toggles, deletes, sheet edits, sync, scheduled posts), so
    /// those sites carry no reload calls of their own; the cycle replaces a
    /// separate statement-day observer. The running-balance preference is in
    /// the key because the fetch only computes balances while it is on.
    private struct ReloadID: Equatable {
        let accountId: String
        let dataVersion: Int
        let search: String
        let statusFilter: TransactionStatusFilter
        let showRunningBalance: Bool
        let cycle: CreditCardCycle?
    }

    private var showRunningBalance: Bool {
        budgetStore.showAccountRunningBalance
    }

    private var reloadID: ReloadID {
        ReloadID(
            accountId: account.id,
            dataVersion: budgetStore.dataVersion,
            search: searchText,
            statusFilter: budgetStore.transactionStatusFilter,
            showRunningBalance: showRunningBalance,
            cycle: budgetStore.activeCreditCardCycle(for: account.id)
        )
    }

    private var statementDue: CreditCardCycle.StatementDue? {
        guard let dues = budgetStore.creditCardStatementDues[account.id] else { return nil }
        return CreditCardCycle.pendingStatementDue(in: dues)
    }

    private var currentBalance: Int {
        budgetStore.accounts.first { $0.id == account.id }?.balance ?? account.balance
    }

    /// Running balances are shown for the unsearched register, status
    /// filters included. The flag snapshots the state the page used.
    private var shouldShowRunningBalance: Bool {
        showRunningBalance && loadedFullHistory
    }

    /// The balance the fetch walks back from, or nil to skip the column. A
    /// search hides it: matches skip rows, so no per-row balance is honest.
    /// Pure so the rule can be covered without constructing a view.
    nonisolated static func runningBalanceAnchor(
        showRunningBalance: Bool,
        isSearching: Bool,
        currentBalance: Int
    ) -> Int? {
        guard showRunningBalance, !isSearching else { return nil }
        return currentBalance
    }

    /// Limit and headroom for a tracked card with a limit set, else nil. Read
    /// once so the visible row and the breakdown row can't disagree.
    private var creditHeadroom: (limit: Int, available: Int)? {
        guard let available = budgetStore.availableCredit(for: account.id),
              let limit = budgetStore.creditCardLimits[account.id] else { return nil }
        return (limit, available)
    }

    private var searchQuery: String? {
        let trimmed = searchText.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// What the Recent Transactions section says when it has no rows. A
    /// search or a status chip gets the neutral message.
    private var emptyTransactionsText: LocalizedStringKey {
        Self.emptyTransactionsText(
            isSearching: searchQuery != nil,
            statusFilter: budgetStore.transactionStatusFilter
        )
    }

    nonisolated static func showsEmptyTransactions(
        isSearching: Bool,
        statusFilter: TransactionStatusFilter,
        schedulesLoaded: Bool,
        hasUpcomingSchedules: Bool,
        scheduleLoadFailed: Bool,
        showUpcomingSchedules: Bool = true
    ) -> Bool {
        isSearching || !statusFilter.includesUpcomingSchedules || !showUpcomingSchedules
            || (schedulesLoaded && !hasUpcomingSchedules && !scheduleLoadFailed)
    }

    /// Pure so tests can reach every branch without a view (same seam as
    /// `MonthPicker.title`).
    nonisolated static func emptyTransactionsText(
        isSearching: Bool,
        statusFilter: TransactionStatusFilter
    ) -> LocalizedStringKey {
        isSearching || statusFilter != .all ? "No matching transactions" : "No transactions"
    }

    /// Pure so the note visibility rule can be covered without constructing a
    /// view. Search still suppresses the note even when the user preference
    /// allows it, because account search is scoped to transactions.
    nonisolated static func showsNote(
        supported: Bool,
        hidden: Bool,
        isSearching: Bool
    ) -> Bool {
        supported && !hidden && !isSearching
    }

    /// Pure so the credit-detail visibility rule can be covered without
    /// constructing a view.
    nonisolated static func showsCreditHeadroom(
        showingBreakdown: Bool,
        hasHeadroom: Bool
    ) -> Bool {
        showingBreakdown && hasHeadroom
    }

    /// The pager is created on first use rather than in init because its
    /// fetch closure needs the environment store, which isn't available
    /// until body/task time. Rebuilt when the account changes: the closure
    /// captures the id, so a reused pager would keep paging the old account.
    private func currentPager() -> TransactionPager {
        if let pager, pagerAccountId == account.id {
            return pager
        }
        let store = budgetStore
        let accountId = account.id
        let created = TransactionPager { offset, limit, search in
            let currentBalance = store.accounts.first { $0.id == accountId }?.balance ?? account.balance
            let runningBalanceStartingAt = Self.runningBalanceAnchor(
                showRunningBalance: store.showAccountRunningBalance,
                isSearching: search != nil,
                currentBalance: currentBalance
            )
            return await store.fetchTransactions(
                accountId: accountId, limit: limit, offset: offset, search: search,
                statusFilter: store.transactionStatusFilter,
                runningBalanceStartingAt: runningBalanceStartingAt
            )
        }
        pager = created
        pagerAccountId = accountId
        return created
    }

    private func reload() async {
        let pager = currentPager()
        // Captured before the fetch, so a search typed mid-fetch can't label
        // that page unsearched.
        let fullHistory = searchQuery == nil
        async let newBreakdown = budgetStore.balanceBreakdown(accountId: account.id)
        async let newNote = budgetStore.fetchNote(id: EntityNote.accountNoteId(account.id))
        async let newCycleSpend = fetchCycleSpend()
        async let newStatements = budgetStore.fetchRecentStatements(accountId: account.id)
        async let page: Void = pager.loadFirstPage(search: searchQuery)
        let result = await (newBreakdown, newNote, newCycleSpend, newStatements, page)
        guard !Task.isCancelled else { return }
        breakdown = result.0
        note = result.1
        cycleSpend = result.2
        recentStatements = result.3
        // Keep the previous column visible until the replacement page lands.
        loadedFullHistory = fullHistory
    }

    private func fetchCycleSpend() async -> Int {
        guard let cycle = budgetStore.activeCreditCardCycle(for: account.id) else { return 0 }
        let range = cycle.cycleRange()
        return await budgetStore.fetchCycleSpend(
            accountId: account.id,
            start: range.start,
            end: range.end
        )
    }

    private func reloadNote() async {
        note = await budgetStore.fetchNote(id: EntityNote.accountNoteId(account.id))
    }

    /// Fire the category-funding automation only for a newly-created manual
    /// standard expense. The callback carries the exact saved row id, so
    /// backdated entries and transactions in other accounts cannot be mixed up.
    private func handleManualTransactionSaved(_ savedTransactionId: String?) {
        CategoryFundingAutomation.processIfNeeded(savedTransactionId, using: budgetStore)
    }

    /// The account's note (GH #198), presented exactly as a category's is (see
    /// CategoryTransactionsView): visible without digging, tap to edit. Hidden
    /// while searching — a search is about finding transactions, not reading
    /// guidance — and on files with no `notes` table, where an edit could never
    /// save.
    private var noteSection: some View {
        Section(String(localized: "common.note")) {
            if note.isEmpty {
                Button {
                    editingNote = true
                } label: {
                    // Tinted: an empty note row is an invitation to act, where
                    // an existing note is content to read.
                    Label(String(localized: "common.addNote"), systemImage: "note.text.badge.plus")
                        .foregroundStyle(Color.accentColor)
                }
                // Plain: a tinted List button would tint the label twice over.
                .buttonStyle(.plain)
                .accessibilityIdentifier("accountNoteRow")
            } else {
                HStack(alignment: .top, spacing: 12) {
                    // Attributed so markdown links and bare URLs in the note
                    // are tappable (GH #190). That's also why this row is a
                    // tap gesture rather than the Button the empty state uses:
                    // a Button label swallows link taps, where links inside a
                    // gesture-carrying row take precedence over the gesture.
                    Text(NoteLinkText.attributed(note.text))
                        .multilineTextAlignment(.leading)
                        // Multi-line notes are the point — let the row grow
                        // instead of truncating the guidance to one line.
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: "pencil")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
                .onTapGesture { editingNote = true }
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isButton)
                .accessibilityIdentifier("accountNoteRow")
            }
        }
    }

    /// The loan's numbers, once its section is expanded.
    @ViewBuilder private func loanBreakdownRows(config: LoanConfig) -> some View {
        breakdownRow(String(localized: "Original Balance"), amount: config.originalBalance)
        breakdownRow(String(localized: "Interest Rate"), value: LoanSummaryRow.percentText(config.annualRatePercent / 100))
        breakdownRow(String(localized: "Monthly Payment"), amount: config.minimumPayment)
        if let escrow = config.escrowOrFees {
            breakdownRow(String(localized: "Escrow or Fees"), amount: escrow)
        }
        if let schedule = config.schedule(accountBalance: currentBalance) {
            breakdownRow(String(localized: "Payments Remaining"), value: "\(schedule.paymentCount)")
            breakdownRow(String(localized: "Interest Remaining"), amount: schedule.totalInterest)
        }
        // The progress ring above counts principal alone; this is the same
        // loan measured the other way, every cent that has gone to it. YNAB
        // splits the two across its Overview and Activity tabs — one
        // scrolling screen shows both.
        if let paid = loanTotalPaid, paid > 0 {
            breakdownRow(String(localized: "Total Paid"), amount: paid)
        }
        breakdownRow(
            String(localized: "Category"),
            value: budgetStore.pairedLoanCategory(for: account.id)?.name
                ?? String(localized: "Not paired")
        )
        if budgetStore.pairedLoanCategory(for: account.id) != nil {
            breakdownRow(
                String(localized: "Payment Target"),
                value: config.targetIsSnoozed(in: BudgetMonthMath.currentMonth())
                    ? String(localized: "Skipped this month")
                    : loanTarget.map { budgetStore.displayBalance($0) }
                    ?? String(localized: "No target set")
            )
        }
    }

    /// Read live: the account can be moved on budget after the loan was set up,
    /// and `recordLoanPayment` refuses it there.
    private var loanIsOnBudget: Bool {
        !budgetStore.offBudgetAccountIds.contains(account.id)
    }

    /// What the loan section lets you do, once expanded.
    @ViewBuilder private func loanActions(config: LoanConfig) -> some View {
        Button {
            showingLoanPayment = true
        } label: {
            Label(String(localized: "Record Payment"), systemImage: "plus.circle")
                .foregroundStyle(Color.accentColor)
        }
        .buttonStyle(.plain)
        .disabled(budgetStore.syncDetachedByRestore || loanIsOnBudget)
        .accessibilityIdentifier("accountLoan.recordPayment")

        if loanIsOnBudget {
            Text(BudgetStoreError.loanAccountOnBudget.localizedDescription)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("accountLoan.onBudgetNote")
        }

        Button {
            pairingLoanCategory = true
        } label: {
            Label(
                budgetStore.pairedLoanCategory(for: account.id) == nil
                    ? String(localized: "Pair With a Category")
                    : String(localized: "Change Paired Category"),
                systemImage: "tag"
            )
            .foregroundStyle(Color.accentColor)
        }
        .buttonStyle(.plain)
        .disabled(budgetStore.syncDetachedByRestore)
        .accessibilityIdentifier("accountLoan.pairCategory")

        if budgetStore.pairedLoanCategory(for: account.id) != nil {
            loanTargetActions(config: config)
        }

        // The terms are most often questioned while looking at the loan
        // itself, so the editor opens from here rather than sending the user
        // back out to the Loans screen.
        Button {
            showingLoanPlanner = true
        } label: {
            Label(String(localized: "Payoff Simulator"), systemImage: "chart.line.downtrend.xyaxis")
                .foregroundStyle(Color.accentColor)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("accountLoan.planner")

        Button {
            showingLoanEditor = true
        } label: {
            Label(String(localized: "Edit Loan"), systemImage: "pencil")
                .foregroundStyle(Color.accentColor)
        }
        .buttonStyle(.plain)
        .disabled(budgetStore.syncDetachedByRestore)
        .accessibilityIdentifier("accountLoan.edit")
    }

    /// Setting and skipping the paired category's payment target.
    ///
    /// Actual creates automations in one place, and turning a notes-managed
    /// category into a UI-managed one takes the editor's own warning and an
    /// explicit Save (with "Save & Un-migrate" as the way back). So this
    /// opens that editor rather than writing a target behind it.
    @ViewBuilder private func loanTargetActions(config: LoanConfig) -> some View {
        Button {
            showingLoanAutomations = true
        } label: {
            Label(
                loanTarget == nil
                    ? String(localized: "Set Payment Target")
                    : String(localized: "Edit Payment Target"),
                systemImage: "target"
            )
            .foregroundStyle(Color.accentColor)
        }
        .buttonStyle(.plain)
        .disabled(budgetStore.syncDetachedByRestore)
        .accessibilityIdentifier("accountLoan.target")

        if loanTarget != nil {
            let month = BudgetMonthMath.currentMonth()
            let isSnoozed = config.targetIsSnoozed(in: month)
            Button {
                Task {
                    await budgetStore.snoozeLoanTarget(
                        accountId: account.id,
                        month: isSnoozed ? nil : month
                    )
                }
            } label: {
                Label(
                    isSnoozed
                        ? String(localized: "Stop Skipping This Month")
                        : String(localized: "Skip This Month"),
                    systemImage: isSnoozed ? "arrow.uturn.backward" : "moon.zzz"
                )
                .foregroundStyle(Color.accentColor)
            }
            .buttonStyle(.plain)
            .disabled(budgetStore.syncDetachedByRestore)
            .accessibilityIdentifier("accountLoan.snooze")
        }
    }

    /// The deposit's terms and where it has got to, once its section is
    /// expanded.
    @ViewBuilder private func depositBreakdownRows(config: DepositConfig) -> some View {
        breakdownRow(
            String(localized: "Type"),
            value: config.kind == .recurring
                ? String(localized: "Recurring Deposit")
                : String(localized: "Fixed Deposit")
        )
        breakdownRow(
            config.kind == .recurring
                ? String(localized: "Contribution Amount")
                : String(localized: "Deposit Amount"),
            amount: config.amount
        )
        if config.kind == .recurring {
            breakdownRow(
                String(localized: "Contribution Frequency"),
                value: DepositEditorView.contributionFrequencyLabel(config.contributionFrequency)
            )
        }
        breakdownRow(String(localized: "Interest Rate"), value: LoanSummaryRow.percentText(config.annualRatePercent / 100))
        breakdownRow(String(localized: "Compounding"), value: DepositEditorView.compoundingLabel(config.compounding))
        breakdownRow(String(localized: "Opened"), value: config.openedOn.displayText)
        breakdownRow(String(localized: "Matures"), value: config.maturityDate.displayText)
        breakdownRow(String(localized: "Deposited"), amount: config.deposited())
        breakdownRow(String(localized: "Interest Earned"), amount: config.interestEarned())
        breakdownRow(String(localized: "Value at Maturity"), amount: config.maturityValue)
    }

    /// The growth chart and the way back to the terms. Split out of the
    /// breakdown so neither overruns ViewBuilder's ten-child limit.
    @ViewBuilder private func depositActions(config: DepositConfig) -> some View {
        DepositGrowthChart(config: config)
            .environmentObject(budgetStore)
            .listRowInsets(EdgeInsets(top: 8, leading: 8, bottom: 8, trailing: 8))

        Button {
            showingDepositEditor = true
        } label: {
            Label(String(localized: "Edit Deposit"), systemImage: "pencil")
                .foregroundStyle(Color.accentColor)
        }
        .buttonStyle(.plain)
        .disabled(budgetStore.syncDetachedByRestore)
        .accessibilityIdentifier("accountDeposit.edit")
    }

    private func refreshLoanTarget() async {
        loanTarget = await budgetStore.loanTargetMonthly(
            accountId: account.id,
            month: BudgetMonthMath.currentMonth()
        )
    }

    private func breakdownRow(_ title: String, amount: Int) -> some View {
        breakdownRow(title, value: budgetStore.displayBalance(amount))
    }

    private func breakdownRow(_ title: String, value: String) -> some View {
        HStack {
            Text(title)
                .foregroundStyle(.secondary)
            Spacer()
            Text(value)
                .foregroundStyle(.secondary)
                .animatedAmount(value)
        }
        .font(.subheadline)
    }

    /// One row of the account's transaction list, built outside `body` so the
    /// view expression stays within the type checker's budget.
    private func transactionRow(_ transaction: Transaction, showDate: Bool = true) -> some View {
        TransactionListRow(
            transaction: transaction,
            showAccount: false,
            showDate: showDate,
            isSelectionMode: $isSelecting,
            isSelected: selectedTransactionIds.contains(transaction.id),
            editing: $editingTransaction,
            onToggleSelect: {
                selectedTransactionIds.formSymmetricDifference([transaction.id])
            }
        )
        // In the row's leading margin, the way Mail marks unread.
        .overlay(alignment: .leading) {
            if budgetStore.unreviewedTransactions[transaction.id] != nil {
                Circle()
                    .fill(Color.accentColor)
                    .frame(width: 7, height: 7)
                    .offset(x: -12)
                    .accessibilityLabel(String(localized: "\(1) new transactions"))
                    .accessibilityIdentifier("transactionRow.unreviewed.\(transaction.id)")
            }
        }
        .swipeActions(edge: .leading) {
            if budgetStore.unreviewedTransactions[transaction.id] != nil {
                MarkReviewedButton(transactionId: transaction.id)
            }
        }
    }

    private func balanceColumn(
        _ title: String,
        cents: Int?,
        alignment: HorizontalAlignment,
        identifier: String
    ) -> some View {
        let value = cents.map(budgetStore.displayBalance) ?? "—"
        return VStack(alignment: alignment, spacing: 2) {
            Text(title)
                .font(.caption)
            Text(value)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .animatedAmount(value)
        }
        .frame(
            maxWidth: .infinity,
            alignment: alignment == .leading ? .leading : .trailing
        )
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(identifier)
    }

    private var balanceHeader: some View {
        HStack(alignment: .top, spacing: 8) {
            balanceColumn(
                String(localized: "Cleared"),
                cents: breakdown?.cleared,
                alignment: .leading,
                identifier: "accountBalance.cleared"
            )

            VStack(alignment: .center, spacing: 2) {
                Button {
                    withAnimation(AppAnimation.disclosure) { showingBreakdown.toggle() }
                } label: {
                    VStack(spacing: 2) {
                        HStack(spacing: 4) {
                            Text(String(localized: "Balance"))
                                .font(.subheadline)
                                .fontWeight(.medium)
                            Image(systemName: "chevron.down")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.tertiary)
                                .rotationEffect(.degrees(showingBreakdown ? 180 : 0))
                                .opacity(breakdown == nil ? 0 : 1)
                        }
                        Text(budgetStore.displayBalance(currentBalance))
                            .font(.headline)
                            .foregroundStyle(balanceColor(for: currentBalance, accent: budgetStore.accent))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            .animatedAmount(budgetStore.displayBalance(currentBalance))
                    }
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("accountBalance.toggle")
                .accessibilityLabel(String(format: String(localized: "Current Balance, %@"), budgetStore.displayBalance(currentBalance)))
                .accessibilityHint(showingBreakdown
                    ? String(localized: "Hides the balance breakdown")
                    : String(localized: "Shows cleared, uncleared, and reconciled balances"))
                .disabled(breakdown == nil)
            }
            .frame(maxWidth: .infinity, alignment: .center)

            balanceColumn(
                String(localized: "Uncleared"),
                cents: breakdown?.uncleared,
                alignment: .trailing,
                identifier: "accountBalance.uncleared"
            )
        }
    }

    private var balanceSection: some View {
        Section {
            balanceHeader

            if showingBreakdown, let breakdown {
                breakdownRow(String(localized: "Reconciled"), amount: breakdown.reconciled)
            }

            let headroom = creditHeadroom
            if Self.showsCreditHeadroom(
                showingBreakdown: showingBreakdown,
                hasHeadroom: headroom != nil
            ), let headroom {
                breakdownRow(String(localized: "Available Credit"), amount: headroom.available)
                breakdownRow(String(localized: "Credit Limit"), amount: headroom.limit)
            }

            if let linked = budgetStore.bankSyncAccount(forAccountId: account.id) {
                let isSyncing = budgetStore.bankSyncingAccountIds.contains(account.id)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        BankSyncBadge(linked: linked, isSyncing: isSyncing)
                        Text(String(localized: "Last Bank Sync"))
                        Spacer()
                        Group {
                            if isSyncing {
                                Text(String(localized: "Syncing..."))
                            } else if let lastSync = linked.lastSync {
                                Text(lastSync, format: .relative(presentation: .named))
                            } else {
                                Text(String(localized: "Never"))
                            }
                        }
                        .foregroundStyle(.secondary)
                    }
                    // Dimmed rather than removed while a sync retries: taking
                    // the line out made the header jump for the sync's length.
                    if let message = linked.attentionMessage {
                        Text(message)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .opacity(isSyncing ? 0.5 : 1)
                    }
                }
                .font(.footnote)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("accountBankSync.status")
            }
        }
    }

    @ViewBuilder private var billingCycleSection: some View {
        if let cycle = budgetStore.activeCreditCardCycle(for: account.id), searchQuery == nil {
            Section {
                let range = cycle.cycleRange()
                let startStr = Transaction.formattedDate(from: range.start.yyyymmdd, style: .abbreviated)
                let endStr = Transaction.formattedDate(from: range.end.yyyymmdd, style: .abbreviated)
                let dueSummary = cycle.dueSummary(dueDate: statementDue?.dueDate)

                // Collapsed by default like the balance breakdown above, but
                // the due date rides on the header row rather than hiding —
                // it's the part of this section worth acting on.
                Button {
                    withAnimation(AppAnimation.disclosure) { showingBillingCycle.toggle() }
                } label: {
                    HStack {
                        Text(String(localized: "Billing Cycle"))
                        Spacer()
                        Text(dueSummary)
                            .fontWeight(.semibold)
                        Image(systemName: "chevron.down")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.tertiary)
                            .rotationEffect(.degrees(showingBillingCycle ? 180 : 0))
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(String(format: String(localized: "Billing Cycle, %@"), dueSummary))
                .accessibilityHint(showingBillingCycle
                    ? String(localized: "Hides the billing cycle details")
                    : String(localized: "Shows the current cycle dates and spend"))

                if showingBillingCycle {
                    breakdownRow(String(localized: "Current Cycle"), value: "\(startStr) – \(endStr)")
                    if let statementDue {
                        if statementDue.isPaid {
                            breakdownRow(String(localized: "Statement Due"), value: String(localized: "Paid"))
                        } else if statementDue.isPending {
                            breakdownRow(String(localized: "Statement Due"), value: String(localized: "Pending"))
                        } else {
                            breakdownRow(String(localized: "Statement Due"), value: budgetStore.displayBalance(statementDue.remainingDue))
                        }
                    }
                    breakdownRow(String(localized: "Cycle Spend"), value: budgetStore.displayBalance(cycleSpend))
                    if let config = budgetStore.creditCardConfigs[account.id],
                       let renewal = CreditCardCycle.upcomingFeeRenewal(
                           fee: config.annualFee,
                           renewalDate: config.annualFeeRenewalDate
                       ) {
                        let dateStr = Transaction.formattedDate(from: renewal.date.yyyymmdd, style: .abbreviated)
                        if let fee = renewal.fee, fee > 0 {
                            breakdownRow(
                                String(localized: "Annual Fee Renewal"),
                                value: "\(budgetStore.displayBalance(fee)) · \(dateStr)"
                            )
                        } else {
                            breakdownRow(
                                String(localized: "Card Anniversary"),
                                value: config.isNoAnnualFee
                                    ? "\(String(localized: "No Annual Fee")) · \(dateStr)"
                                    : dateStr
                            )
                        }
                    }

                    if !recentStatements.isEmpty {
                        ForEach(recentStatements) { statement in
                            let sStartStr = Transaction.formattedDate(from: statement.startDate.yyyymmdd, style: .abbreviated)
                            let sEndStr = Transaction.formattedDate(from: statement.endDate.yyyymmdd, style: .abbreviated)
                            Button {
                                selectedStatement = statement
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("\(sStartStr) – \(sEndStr)")
                                            .foregroundStyle(.primary)
                                        if statement.isPaid {
                                            Text(String(localized: "Paid"))
                                                .font(.caption)
                                                .foregroundStyle(.green)
                                        } else if statement.isPending {
                                            Text(String(localized: "Pending"))
                                                .font(.caption)
                                                .foregroundStyle(.orange)
                                        } else {
                                            let dueStr = Transaction.formattedDate(from: statement.dueDate.yyyymmdd, style: .abbreviated)
                                            Text(String(format: String(localized: "Due %@"), dueStr))
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                    Spacer()
                                    Text(budgetStore.displayBalance(statement.statementBalance))
                                        .fontWeight(.semibold)
                                        .foregroundStyle(.primary)
                                    Image(systemName: "chevron.right")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(.tertiary)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(String(format: String(localized: "Statement %1$@ to %2$@, %3$@"), sStartStr, sEndStr, budgetStore.displayBalance(statement.statementBalance)))
                        }
                    }
                }
            }
        }
    }

    /// Payoff tracking for an account marked as a loan. Collapsed by default
    /// like the billing cycle above, with the payoff date riding on the header
    /// row — that's the part worth acting on. Read-only: the terms are edited
    /// on the Loans screen.
    @ViewBuilder private var loanSection: some View {
        if let config = budgetStore.activeLoanConfig(for: account.id), searchQuery == nil {
            Section {
                let summary = config.payoffSummary(accountBalance: currentBalance)
                let fraction = config.fractionPaidOff(accountBalance: currentBalance)

                Button {
                    withAnimation(AppAnimation.disclosure) { showingLoanDetails.toggle() }
                } label: {
                    VStack(spacing: 6) {
                        HStack {
                            Text(String(localized: "Loan"))
                            Spacer()
                            Text(summary)
                                .fontWeight(.semibold)
                            Image(systemName: "chevron.down")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.tertiary)
                                .rotationEffect(.degrees(showingLoanDetails ? 180 : 0))
                        }
                        ProgressView(value: fraction)
                            .tint(.accentColor)
                        HStack {
                            Text(LoanSummaryRow.progressText(fraction))
                            Spacer()
                            Text(String(format: String(localized: "of %@"), budgetStore.displayBalance(config.originalBalance)))
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("accountLoan.toggle")
                .accessibilityLabel(String(format: String(localized: "Loan, %1$@, %2$@"), LoanSummaryRow.progressText(fraction), summary))
                .accessibilityHint(showingLoanDetails
                    ? String(localized: "Hides the loan details")
                    : String(localized: "Shows the loan's rate, payment and remaining interest"))

                if showingLoanDetails {
                    // Split in two so neither overruns ViewBuilder's ten-child
                    // limit as the loan grows more to say.
                    loanBreakdownRows(config: config)
                    loanActions(config: config)
                }
            }
            // Keyed on the store's data version so recording a payment
            // refreshes the total without the screen having to know it was
            // the cause — even one that leaves the balance where it was.
            .task(id: budgetStore.dataVersion) {
                loanTotalPaid = await budgetStore.totalPaidIntoLoan(accountId: account.id)
                await refreshLoanTarget()
            }
        }
    }

    /// Growth tracking for an account marked as a deposit. Same collapsed
    /// shape as the loan section above, measuring the other direction: the
    /// progress bar runs through the term rather than down the balance, and
    /// the header carries what the deposit is worth today.
    @ViewBuilder private var depositSection: some View {
        if let config = budgetStore.activeDepositConfig(for: account.id), searchQuery == nil {
            Section {
                let today = DayDate.today()
                let summary = DepositSummaryRow.maturitySummary(config, on: today)
                let value = budgetStore.displayBalance(config.value(on: today))

                Button {
                    withAnimation(AppAnimation.disclosure) { showingDepositDetails.toggle() }
                } label: {
                    VStack(spacing: 6) {
                        HStack {
                            Text(String(localized: "Deposit"))
                            Spacer()
                            Text(value)
                                .fontWeight(.semibold)
                            Image(systemName: "chevron.down")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.tertiary)
                                .rotationEffect(.degrees(showingDepositDetails ? 180 : 0))
                        }
                        ProgressView(value: config.fractionElapsed(on: today))
                            .tint(.accentColor)
                        HStack {
                            Text(summary)
                            Spacer()
                            Text(String(format: String(localized: "%@ interest"), budgetStore.displayBalance(config.interestEarned(on: today))))
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("accountDeposit.toggle")
                .accessibilityLabel(String(format: String(localized: "Deposit, %1$@, %2$@"), value, summary))
                .accessibilityHint(showingDepositDetails
                    ? String(localized: "Hides the deposit details")
                    : String(localized: "Shows the deposit's rate, term and growth"))

                if showingDepositDetails {
                    depositBreakdownRows(config: config)
                    depositActions(config: config)
                }
            }
        }
    }

    @ViewBuilder private var notesSection: some View {
        if Self.showsNote(
            supported: note.supported,
            hidden: hideNotes,
            isSearching: searchQuery != nil
        ) {
            noteSection
        }
    }

    private var upcomingScheduleEntries: [UpcomingScheduleEntry] {
        budgetStore.upcomingRegisterEntries(accountId: account.id)
    }

    @ViewBuilder private var transactionSection: some View {
        let shouldShowUpcomingSchedules = showUpcomingSchedules
            && searchQuery == nil && budgetStore.transactionStatusFilter.includesUpcomingSchedules
        let scheduledEntries = shouldShowUpcomingSchedules && budgetStore.schedulesLoaded
            ? upcomingScheduleEntries : []

        if shouldShowUpcomingSchedules {
            if budgetStore.scheduleLoadError != nil {
                Section {
                    Label(
                        String(localized: "Unable to load scheduled transactions"),
                        systemImage: "exclamationmark.triangle"
                    )
                    .foregroundStyle(.secondary)
                }
            }
            if !scheduledEntries.isEmpty {
                UpcomingScheduleSections(
                    entries: scheduledEntries,
                    showRunningBalance: shouldShowRunningBalance
                )
            }
        }
        if let pager, !pager.transactions.isEmpty {
            let displayedTransactions = pager.transactions
            if budgetStore.transactionDisplayMode == .groupedByDate {
                let groups = displayedTransactions.groupedByDate()
                ForEach(groups) { group in
                    Section(group.title) {
                        ForEach(group.transactions) { transaction in
                            transactionRow(transaction, showDate: false)
                        }
                        // The sentinel rides in the last date section so
                        // grouped mode doesn't grow a headerless section
                        // (and its gap) of its own.
                        if pager.hasMore, group.id == groups.last?.id {
                            TransactionPagingSentinel(pager: pager)
                        }
                    }
                }
            } else {
                Section("Recent Transactions") {
                    ForEach(displayedTransactions) { transaction in
                        transactionRow(transaction)
                    }
                    if pager.hasMore {
                        TransactionPagingSentinel(pager: pager)
                    }
                }
            }
        } else {
            // Header stays put while the first page is still loading, so
            // the screen doesn't reflow once the rows land.
            Section("Recent Transactions") {
                if pager != nil {
                    if Self.showsEmptyTransactions(
                        isSearching: searchQuery != nil,
                        statusFilter: budgetStore.transactionStatusFilter,
                        schedulesLoaded: budgetStore.schedulesLoaded,
                        hasUpcomingSchedules: !scheduledEntries.isEmpty,
                        scheduleLoadFailed: budgetStore.scheduleLoadError != nil,
                        showUpcomingSchedules: showUpcomingSchedules
                    ) {
                        Text(emptyTransactionsText)
                            .foregroundStyle(.secondary)
                    } else if !budgetStore.schedulesLoaded {
                        ProgressView()
                    }
                }
            }
        }
    }

    @ToolbarContentBuilder
    private var accountToolbarContent: some ToolbarContent {
        // No + up here: the floating button opens the same sheet, and three
        // buttons beside a long account name made iOS drop the menu.
        if isSelecting {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Done") {
                    withAnimation {
                        isSelecting = false
                        selectedTransactionIds.removeAll()
                    }
                }
            }
        }
        // An explicit menu rather than `.secondaryAction` items: iOS draws
        // the icons of an automatic overflow menu in the accent color, unlike
        // every other menu in the app.
        MoreToolbarMenu {
            Section {
                if !isSelecting {
                    Button {
                        withAnimation { isSelecting = true }
                    } label: {
                        Label("Select Transactions", systemImage: "checkmark.circle")
                    }
                }
                if WalletImportView.isSupported {
                    Button {
                        showingWalletImport = true
                    } label: {
                        Label("Import from Wallet", systemImage: "wallet.pass")
                    }
                }
                if budgetStore.unreviewedCount(forAccountId: account.id) > 0 {
                    Button {
                        budgetStore.markAccountReviewed(account.id)
                    } label: {
                        Label(String(localized: "Mark All Reviewed"), systemImage: "checkmark.circle")
                    }
                    .accessibilityIdentifier("accountDetail.markAllReviewed")
                }
                if let linked = budgetStore.bankSyncAccount(forAccountId: account.id) {
                    Button {
                        Task { await budgetStore.runBankSync(accountIds: [account.id]) }
                    } label: {
                        Label("Sync from Bank", systemImage: "building.columns")
                    }
                    .disabled(budgetStore.isBankSyncing)

                    // Not for providers Actuali doesn't support: unlinking
                    // GoCardless must also revoke the bank's access on the
                    // server, which only the web app does.
                    if linked.source != nil {
                        Button(role: .destructive) {
                            showingUnlinkConfirmation = true
                        } label: {
                            Label(
                                linked.source == .financeKit
                                    ? String(localized: "Reset Wallet Link")
                                    : String(localized: "Unlink"),
                                systemImage: "link.badge.plus"
                            )
                        }
                        .disabled(budgetStore.isBankSyncing)
                        .accessibilityIdentifier("accountDetail.unlinkBankSync")
                    }
                }
            }
            Section {
                Toggle(isOn: $budgetStore.showTransactionStatusFilters) {
                    Label("Status Filters", systemImage: "line.3.horizontal.decrease.circle")
                }
                TransactionGroupingToggle()
                UpcomingSchedulesVisibilityToggle()
                if note.supported {
                    Toggle(isOn: $hideNotes) {
                        Label(
                            "Hide Notes",
                            systemImage: hideNotes ? "eye.slash" : "eye"
                        )
                    }
                    .accessibilityIdentifier("accountDetails.notesVisibility")
                }
                Toggle(isOn: $budgetStore.showAccountRunningBalance) {
                    Label(
                        "Show Running Balance",
                        systemImage: showRunningBalance ? "eye" : "eye.slash"
                    )
                }
            }
            Section {
                if !budgetStore.syncDetachedByRestore,
                   budgetStore.activeCreditCardCycle(for: account.id) != nil {
                    Button {
                        showingCreditCardEditor = true
                    } label: {
                        Label(String(localized: "Edit Card"), systemImage: "creditcard")
                    }
                    .accessibilityIdentifier("accountDetails.editCard")
                }
                Button {
                    showingStatementReconcile = true
                } label: {
                    Label("Reconcile Statement", systemImage: "doc.text.magnifyingglass")
                }
                .accessibilityIdentifier("accountDetail.reconcileStatement")
                Button {
                    showingReconcile = true
                } label: {
                    Label("Reconcile", systemImage: "lock.fill")
                }
            }
        }
    }

    var body: some View {
        List {
            balanceSection
            billingCycleSection
            loanSection
            depositSection
            notesSection.animation(AppAnimation.disclosure, value: hideNotes)
            transactionSection
        }
        // The header sections (balance, billing cycle, note) are one or two rows
        // each, so the stock inset-grouped gaps pushed the transactions off
        // screen. Tighter spacing top and between.
        .contentMargins(.top, 8, for: .scrollContent)
        .listSectionSpacing(.compact)
        // Before `.onDemandSearch` so the iOS 18 fallback search bar opens
        // above the banner, and outside `List` so Lock/Exit stay reachable
        // while scrolling down the register.
        .pinnedBar(edge: .top, fallback: AnyShapeStyle(Color(.systemGroupedBackground))) {
            if let target = reconciliationTarget {
                ReconciliationBanner(accountID: account.id, target: target) {
                    reconciliationTarget = nil
                }
                .id(target)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
            }
        }
        .readableWidth()
        // Before the sheets below, not after them: a sheet takes on the
        // refresh action of the view it is attached to, and then a swipe down
        // on the add or edit form refreshes instead of closing it.
        .refreshable {
            await budgetStore.sync()
            // Not every sync bumps dataVersion (no database, a budget switch
            // or a failed read return early), so re-read explicitly: a pull
            // must always show what is on disk.
            await reload()
        }
        // Adds to this account. Selecting hides the tab bar and puts the bulk
        // action bar at the bottom, where the button would sit on it.
        .quickAddButton(isVisible: !isSelecting && !account.closed) { sourceID in
            addTransactionSource = AddTransactionSource(id: sourceID)
        }
        .environment(\.quickAddNamespace, addTransactionNamespace)
        .navigationTitle(account.name)
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: account.id) {
            reconciliationTarget = nil
        }
        .onDemandSearch(
            text: $searchText,
            isPresented: $isTransactionSearchActive,
            isFocused: $isTransactionSearchFocused,
            prompt: "Search transactions",
            accessibilityPrefix: "accountDetails"
        )
        .toolbar {
            ToolbarItem(placement: .principal) {
                HStack(spacing: 8) {
                    AccountAvatar(account: account)
                    Text(account.name)
                        .font(.headline)
                        .lineLimit(1)
                }
                .accessibilityElement(children: .combine)
            }
            accountToolbarContent
        }
        .safeAreaInset(edge: .bottom) {
            if isSelecting, let pager {
                TransactionBulkActionBar(
                    transactions: pager.transactions,
                    selectedIds: $selectedTransactionIds,
                    isSelecting: $isSelecting
                )
            }
        }
        .toolbar(isSelecting ? .hidden : .visible, for: .tabBar)
        .sheet(isPresented: $showingLoanPlanner) {
            if let config = budgetStore.activeLoanConfig(for: account.id) {
                LoanPayoffPlannerView(account: account, config: config)
                    .environmentObject(budgetStore)
            }
        }
        .sheet(isPresented: $showingLoanPayment) {
            if let config = budgetStore.activeLoanConfig(for: account.id) {
                LoanPaymentView(account: account, config: config, balance: currentBalance)
                    .environmentObject(budgetStore)
            }
        }
        .sheet(isPresented: $pairingLoanCategory, onDismiss: {
            Task { await refreshLoanTarget() }
        }) {
            LoanCategoryPairingView(accountId: account.id)
                .environmentObject(budgetStore)
        }
        .sheet(isPresented: $showingLoanAutomations, onDismiss: {
            Task { await refreshLoanTarget() }
        }) {
            if let category = budgetStore.pairedLoanCategory(for: account.id) {
                BudgetAutomationsSheet(
                    categoryId: category.id,
                    month: BudgetMonthMath.currentMonth()
                )
                .environmentObject(budgetStore)
            }
        }
        .sheet(isPresented: $showingCreditCardEditor) {
            if let config = budgetStore.creditCardConfigs[account.id], !account.closed {
                CreditCardEditorSheet(mode: .edit(accountId: account.id, config: config))
                    .environmentObject(budgetStore)
            }
        }
        .sheet(isPresented: $showingDepositEditor) {
            if let config = budgetStore.activeDepositConfig(for: account.id) {
                DepositEditorView(mode: .edit(accountId: account.id, config: config))
                    .environmentObject(budgetStore)
            }
        }
        .sheet(isPresented: $showingLoanEditor) {
            // Read at presentation rather than captured with the button, so
            // the editor opens on the current terms even if a sync landed
            // between the tap and the sheet.
            if let config = budgetStore.activeLoanConfig(for: account.id) {
                LoanEditorView(mode: .edit(accountId: account.id, config: config))
                    .environmentObject(budgetStore)
            }
        }
        .sheet(isPresented: $showingStatementReconcile) {
            StatementReconcileView(account: account)
                .environmentObject(budgetStore)
        }
        .sheet(isPresented: $showingReconcile) {
            ReconcileView(account: account) { targetBalance in
                reconciliationTarget = targetBalance
            }
            .environmentObject(budgetStore)
        }
        .sheet(isPresented: $showingWalletImport) {
            WalletImportView(preselectedAccountId: account.id)
                .environmentObject(budgetStore)
        }
        .confirmationDialog(
            "Unlink \(account.name)?",
            isPresented: $showingUnlinkConfirmation,
            titleVisibility: .visible
        ) {
            Button("Unlink", role: .destructive) {
                Task {
                    do {
                        try await budgetStore.unlinkBankAccount(accountId: account.id)
                    } catch {
                        unlinkErrorMessage = error.localizedDescription
                    }
                }
            }
            .accessibilityIdentifier("accountDetail.unlinkBankSync.confirm")
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Transactions already imported stay in the account.")
        }
        .alert(
            "Bank Sync",
            isPresented: Binding(
                get: { unlinkErrorMessage != nil },
                set: {
                    if !$0 {
                        unlinkErrorMessage = nil
                    }
                }
            )
        ) {
            Button("OK", role: .cancel) { unlinkErrorMessage = nil }
        } message: {
            Text(unlinkErrorMessage ?? "")
        }
        .sheet(item: $addTransactionSource) { source in
            AddTransactionView(
                accountId: account.id,
                onSaved: handleManualTransactionSaved
            )
            .environmentObject(budgetStore)
            .addTransactionZoom(from: source.id, in: addTransactionNamespace)
        }
        .sheet(item: $editingTransaction) { transaction in
            AddTransactionView(editing: transaction)
                .environmentObject(budgetStore)
        }
        .sheet(isPresented: $editingNote, onDismiss: {
            // Only the note needs re-reading — a note save doesn't touch
            // transactions or the balance.
            Task { await reloadNote() }
        }) {
            NoteEditorView(
                noteId: EntityNote.accountNoteId(account.id),
                title: account.name,
                note: note.text
            )
            .environmentObject(budgetStore)
        }
        .sheet(item: $selectedStatement) { statement in
            CreditCardStatementDetailView(account: account, statement: statement)
                .environmentObject(budgetStore)
        }
        .onChange(of: account.id) {
            // Search belongs to the selected account; don't carry a hidden filter
            // or an open search field into the next account in the iPad split view.
            isTransactionSearchActive = false
            isTransactionSearchFocused = false
            searchText = ""
        }
        .task(id: reloadID) {
            let searchChanged = previousSearchText != searchText
            previousSearchText = searchText
            if pagerAccountId != account.id {
                // Drop the previous account's page and balance split rather
                // than showing them while the new ones load — and its
                // selection state, which was scoped to its rows.
                pager = nil
                breakdown = nil
                showingBreakdown = false
                cycleSpend = 0
                recentStatements = []
                isSelecting = false
                selectedTransactionIds.removeAll()
            } else if searchChanged, searchQuery != nil {
                // Debounce keystrokes; the initial (empty) load and account
                // switches run immediately.
                try? await Task.sleep(for: .milliseconds(250))
                if Task.isCancelled {
                    return
                }
            }
            await reload()
        }
        .task { await budgetStore.loadSchedules() }
    }
}

private struct AddTransactionSource: Identifiable {
    let id: UUID
}

#Preview {
    NavigationStack {
        AccountDetailView(
            account: Account(
                id: "1",
                name: "Checking",
                type: .checking,
                offBudget: false,
                closed: false,
                sortOrder: 0,
                balance: 245_073
            )
        )
        .environmentObject(BudgetStore.previewInstance())
    }
}
