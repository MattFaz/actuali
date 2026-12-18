import SwiftUI

enum SchedulesListLocalization {
    nonisolated static func completedFooter(
        count: Int, locale: Locale, bundle: Bundle = .main
    ) -> String {
        String(localized: LocalizedStringResource(
            String.LocalizationValue("\(count) completed schedules hidden."),
            locale: locale, bundle: bundle
        ))
    }
}

/// The scheduled-transactions screen (GH #221). Read-only in M2; the toolbar
/// add button, row navigation and swipe actions arrive with M4 and M5.
///
/// Completed schedules are hidden behind a toggle, matching the web — a
/// finished schedule is history, not something to scroll past every time.
struct SchedulesListView: View {
    @EnvironmentObject private var budgetStore: BudgetStore
    @Environment(\.locale) private var locale

    @State private var searchText = ""
    @State private var showCompleted = false
    @State private var isAddingSchedule = false

    @State private var pendingDelete: ScheduleSummary?
    @State private var actionError: String?

    /// Row actions all write to the server; surface failures rather than
    /// letting a tap look like it worked.
    private func run(_ operation: @escaping () async throws -> Void) {
        Task {
            do { try await operation() }
            catch { actionError = error.localizedDescription }
        }
    }

    var body: some View {
        Group {
            if visibleSchedules.isEmpty {
                emptyState
            } else {
                List {
                    Section {
                        ForEach(visibleSchedules) { schedule in
                            NavigationLink {
                                ScheduleEditView(editing: schedule, budgetStore: budgetStore)
                            } label: {
                                ScheduleRow(
                                    schedule: schedule,
                                    status: budgetStore.scheduleStatuses[schedule.id] ?? .scheduled,
                                    accountName: accountName(schedule),
                                    payeeName: payeeName(schedule)
                                )
                            }
                            .swipeActions(edge: .trailing) {
                                Button(role: .destructive) {
                                    pendingDelete = schedule
                                } label: {
                                    Label(ReportStrings.text("Delete", locale: locale), systemImage: "trash")
                                }

                                // Only a recurrence has a next occurrence to
                                // skip to; skipScheduleNextDate throws on
                                // anything else.
                                if !schedule.completed, schedule.isRecurring {
                                    Button {
                                        run { try await budgetStore.skipScheduleNextDate(schedule) }
                                    } label: {
                                        Label(ReportStrings.text("Skip", locale: locale), systemImage: "forward.end")
                                    }
                                    .tint(.orange)
                                }
                            }
                            .contextMenu {
                                if !schedule.completed {
                                    Button {
                                        run { try await budgetStore.postScheduleTransaction(schedule, today: false) }
                                    } label: {
                                        Label(ReportStrings.text("Post Transaction", locale: locale), systemImage: "plus.circle")
                                    }
                                    Button {
                                        run { try await budgetStore.postScheduleTransaction(schedule, today: true) }
                                    } label: {
                                        Label(ReportStrings.text("Post Transaction Today", locale: locale), systemImage: "calendar.badge.plus")
                                    }
                                    if schedule.isRecurring {
                                        Button {
                                            run { try await budgetStore.skipScheduleNextDate(schedule) }
                                        } label: {
                                            Label(ReportStrings.text("Skip Next Date", locale: locale), systemImage: "forward.end")
                                        }
                                    }
                                }

                                Divider()

                                Button {
                                    run { try await budgetStore.setScheduleCompleted(
                                        schedule, completed: !schedule.completed
                                    ) }
                                } label: {
                                    schedule.completed
                                        ? Label(ReportStrings.text("Restart", locale: locale), systemImage: "arrow.clockwise")
                                        : Label(ReportStrings.text("Mark Completed", locale: locale), systemImage: "checkmark.seal")
                                }

                                Button(role: .destructive) {
                                    pendingDelete = schedule
                                } label: {
                                    Label(ReportStrings.text("Delete", locale: locale), systemImage: "trash")
                                }
                            }
                        }
                    } footer: {
                        if completedCount > 0, !showCompleted {
                            Text(SchedulesListLocalization.completedFooter(
                                count: completedCount, locale: locale
                            ))
                        }
                    }
                }
            }
        }
        .navigationTitle(ReportStrings.text("Scheduled Transactions", locale: locale))
        .navigationBarTitleDisplayMode(.inline)
        .searchable(
            text: $searchText,
            placement: .navigationBarDrawer(displayMode: .always),
            prompt: ReportStrings.text("Search schedules", locale: locale)
        )
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink {
                    BillsCalendarView()
                } label: {
                    Label("Calendar", systemImage: "calendar")
                }
                .tint(.primary)
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Toggle(ReportStrings.text("Show Completed", locale: locale), isOn: $showCompleted)

                    NavigationLink {
                        DiscoverSchedulesView()
                    } label: {
                        Label(ReportStrings.text("Find Schedules", locale: locale), systemImage: "sparkle.magnifyingglass")
                    }
                } label: {
                    Label(ReportStrings.text("Options", locale: locale), systemImage: "ellipsis")
                }
                // Toolbar icons stay neutral, like MoreToolbarMenu, not the accent color.
                .tint(.primary)
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    isAddingSchedule = true
                } label: {
                    Label(ReportStrings.text("Add Schedule", locale: locale), systemImage: "plus")
                }
                .disabled(budgetStore.accounts.allSatisfy(\.closed))
                .tint(.primary)
            }
        }
        .refreshable { await budgetStore.loadSchedules() }
        .task { await budgetStore.loadSchedules() }
        .sheet(isPresented: $isAddingSchedule) {
            NavigationStack {
                ScheduleEditView(budgetStore: budgetStore)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button(ReportStrings.text("Cancel", locale: locale)) { isAddingSchedule = false }
                        }
                    }
            }
        }
        .confirmationDialog(
            pendingDelete.map { _ in ReportStrings.text("Delete this schedule?", locale: locale) } ?? "",
            isPresented: Binding(
                get: { pendingDelete != nil },
                set: {
                    if !$0 {
                        pendingDelete = nil
                    }
                }
            ),
            titleVisibility: .visible
        ) {
            Button(ReportStrings.text("Delete Schedule", locale: locale), role: .destructive) {
                guard let schedule = pendingDelete else { return }
                run { try await budgetStore.deleteSchedule(schedule) }
            }
        } message: {
            Text(ReportStrings.text("Transactions this schedule already created are kept.", locale: locale))
        }
        .alert(ReportStrings.text("Action Failed", locale: locale), isPresented: Binding(
            get: { actionError != nil },
            set: {
                if !$0 {
                    actionError = nil
                }
            }
        )) {
            Button(ReportStrings.text("OK", locale: locale)) {}
        } message: {
            Text(actionError ?? "")
        }
    }

    @ViewBuilder
    private var emptyState: some View {
        if !searchText.isEmpty {
            ContentUnavailableView.search(text: searchText)
        } else {
            ContentUnavailableView {
                Label(ReportStrings.text("No Scheduled Transactions", locale: locale), systemImage: "calendar.badge.clock")
            } description: {
                Text(ReportStrings.text("Create a schedule to track a recurring bill or paycheck.", locale: locale))
            } actions: {
                Button(ReportStrings.text("New Schedule", locale: locale)) { isAddingSchedule = true }
            }
        }
    }

    // MARK: - Filtering

    private var completedCount: Int {
        budgetStore.schedules.filter(\.completed).count
    }

    private var visibleSchedules: [ScheduleSummary] {
        budgetStore.schedules
            .filter { showCompleted || !$0.completed }
            .filter { matchesSearch($0) }
    }

    /// Search covers everything visible on the row, so typing an account or
    /// payee name finds the schedule even when it was never given a name.
    private func matchesSearch(_ schedule: ScheduleSummary) -> Bool {
        guard !searchText.isEmpty else { return true }
        let haystack = [
            schedule.name,
            payeeName(schedule),
            accountName(schedule),
            ScheduleDescription.dateSummary(schedule.dateCondition, locale: locale, bundle: .main),
        ]
        .compactMap(\.self)
        .joined(separator: " ")
        return haystack.localizedCaseInsensitiveContains(searchText)
    }

    private func accountName(_ schedule: ScheduleSummary) -> String? {
        schedule.accountId.flatMap { id in
            budgetStore.accounts.first { $0.id == id }?.name
        }
    }

    private func payeeName(_ schedule: ScheduleSummary) -> String? {
        schedule.payeeId.flatMap { id in
            budgetStore.payees.first { $0.id == id }?.name
        }
    }
}

/// One schedule in the list.
struct ScheduleRow: View {
    @EnvironmentObject private var budgetStore: BudgetStore
    @Environment(\.locale) private var locale

    let schedule: ScheduleSummary
    let status: ScheduleStatus
    let accountName: String?
    let payeeName: String?
    var runningBalance: Int?
    var showsNextDate = true
    /// The other side of a transfer booked on another account.
    var inverted = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(title)
                    .font(.body.weight(.medium))
                    .lineLimit(1)
                ScheduleStatusBadge(status: status)
                Spacer()
                Text(Self.amountText(schedule, inverted: inverted) { budgetStore.displayBalance($0) })
                    .font(.body)
                    .monospacedDigit()
                    .foregroundStyle(schedule.postAmount * (inverted ? -1 : 1) > 0 ? Color.green : Color.primary)
            }
            HStack {
                if let accountName, !accountName.isEmpty {
                    Text(accountName)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                if schedule.isRecurring {
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel(ReportStrings.text("Recurring", locale: locale))
                }
                if let runningBalance {
                    Text(budgetStore.displayBalance(runningBalance))
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(balanceColor(for: runningBalance, accent: budgetStore.accent))
                }
                if showsNextDate {
                    Text(nextDateText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("scheduleRow.\(schedule.id)")
    }

    /// A schedule need not have a name; fall back to the payee, then the
    /// account, so the row is never blank.
    private var title: String {
        if let name = schedule.name, !name.isEmpty {
            return name
        }
        if let payeeName, !payeeName.isEmpty {
            return payeeName
        }
        return accountName ?? ReportStrings.text("Schedule", locale: locale)
    }

    private var nextDateText: String {
        guard let nextDate = schedule.nextDate else {
            return ReportStrings.text("No next date", locale: locale)
        }
        return ScheduleDescription.mediumDate(nextDate, locale: locale)
    }

    /// `~` for an approximate amount and a range for `isbetween`, matching the
    /// web's amount cell.
    nonisolated static func amountText(
        _ schedule: ScheduleSummary, inverted: Bool, format: (Int) -> String
    ) -> String {
        let sign = inverted ? -1 : 1
        switch (schedule.amountOp, schedule.amount) {
        case (.isBetween, .range(let low, let high)):
            let ordered = [low * sign, high * sign].sorted()
            return "\(format(ordered[0])) – \(format(ordered[1]))"
        default:
            return formattedAmount(format(schedule.postAmount * sign), amountOp: schedule.amountOp)
        }
    }

    nonisolated static func formattedAmount(_ amount: String, amountOp: ScheduleAmountOp) -> String {
        amountOp == .isApprox ? "~ " + amount : amount
    }
}

struct UpcomingSchedulesVisibilityToggle: View {
    @AppStorage("showUpcomingScheduledTransactions") private var showUpcomingSchedules = true

    var body: some View {
        Toggle(isOn: $showUpcomingSchedules) {
            Label("Show Upcoming Scheduled Transactions", systemImage: "calendar.badge.clock")
        }
        .accessibilityIdentifier("scheduleRegister.visibility")
    }
}

struct UpcomingScheduleSections: View {
    @EnvironmentObject private var budgetStore: BudgetStore
    @Environment(\.locale) private var locale

    let entries: [UpcomingScheduleEntry]
    var showRunningBalance = false
    @AppStorage("upcomingScheduledTransactionsExpanded") private var isExpanded = true
    @State private var actionError: String?
    @State private var actionEntryId: String?
    @State private var editingSchedule: ScheduleSummary?

    private func run(_ operation: @escaping () async throws -> Void) {
        Task {
            do { try await operation() }
            catch { actionError = error.localizedDescription }
        }
    }

    private var entriesByDate: [(key: DayDate, value: [UpcomingScheduleEntry])] {
        Dictionary(grouping: entries, by: \.date).sorted { $0.key > $1.key }
    }

    /// A row's dialog goes away with its row (a sync posts or completes the
    /// schedule) without running its binding's setter, so a pending schedule
    /// would reopen the menu untapped when its row comes back.
    nonisolated static func hasStaleAction(_ actionId: String?, visibleIds: [String]) -> Bool {
        actionId.map { !visibleIds.contains($0) } ?? false
    }

    @ViewBuilder private func scheduleActions(_ schedule: ScheduleSummary) -> some View {
        Button {
            run { try await budgetStore.postScheduleTransaction(schedule, today: false) }
        } label: {
            Text("Post Transaction")
        }
        .accessibilityIdentifier("scheduleRegister.post.\(schedule.id)")
        Button {
            run { try await budgetStore.postScheduleTransaction(schedule, today: true) }
        } label: {
            Text("Post Transaction Today")
        }
        .accessibilityIdentifier("scheduleRegister.postToday.\(schedule.id)")
        if schedule.isRecurring {
            Button {
                run { try await budgetStore.skipScheduleNextDate(schedule) }
            } label: {
                Text("Skip Next Date")
            }
            .accessibilityIdentifier("scheduleRegister.skip.\(schedule.id)")
        }
        Button("Edit") { editingSchedule = schedule }
            .accessibilityIdentifier("scheduleRegister.edit.\(schedule.id)")
    }

    var body: some View {
        Section {} header: {
            Button {
                isExpanded.toggle()
            } label: {
                HStack(spacing: 8) {
                    DisclosureChevron(isExpanded: isExpanded)
                    Text("Upcoming Scheduled Transactions")
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier("scheduleRegister.expansion")
            .accessibilityValue(isExpanded ? String(localized: "expanded") : String(localized: "collapsed"))
            .accessibilityHint(isExpanded
                ? String(localized: "Collapses this section")
                : String(localized: "Expands this section"))
            .sheet(item: $editingSchedule) { schedule in
                NavigationStack {
                    ScheduleEditView(editing: schedule, budgetStore: budgetStore)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("Cancel") { editingSchedule = nil }
                                    .accessibilityIdentifier("scheduleRegister.cancelEdit")
                            }
                        }
                }
            }
            .alert(ReportStrings.text("Action Failed", locale: locale), isPresented: Binding(
                get: { actionError != nil },
                set: {
                    if !$0 {
                        actionError = nil
                    }
                }
            )) {
                Button(ReportStrings.text("OK", locale: locale)) {}
            } message: {
                Text(actionError ?? "")
            }
            .onChange(of: entries.map(\.id)) { _, ids in
                if Self.hasStaleAction(actionEntryId, visibleIds: ids) {
                    actionEntryId = nil
                }
            }
            .textCase(nil)
        }
        if isExpanded {
            ForEach(entriesByDate, id: \.key) { group in
                Section(Transaction.formattedDate(from: group.key.yyyymmdd, style: .long)) {
                    ForEach(group.value) { entry in
                        let schedule = entry.schedule
                        Button {
                            actionEntryId = entry.id
                        } label: {
                            let names = entry.names(
                                account: { id in budgetStore.accounts.first { $0.id == id }?.name },
                                payee: { id in budgetStore.payees.first { $0.id == id }?.name }
                            )
                            ScheduleRow(
                                schedule: schedule,
                                status: entry.status(in: budgetStore.scheduleStatuses),
                                accountName: names.account,
                                payeeName: names.payee,
                                runningBalance: showRunningBalance ? entry.runningBalance : nil,
                                showsNextDate: false,
                                inverted: entry.invertedInto != nil
                            )
                        }
                        .accessibilityIdentifier("scheduleRegister.row.\(schedule.id).\(entry.date.iso)")
                        // Per row, so the iOS 26 popover anchors to the tapped row (GH #675).
                        .confirmationDialog(
                            String(localized: "Scheduled Transactions"),
                            isPresented: Binding(
                                get: { actionEntryId == entry.id },
                                set: {
                                    if !$0 {
                                        actionEntryId = nil
                                    }
                                }
                            ),
                            titleVisibility: .visible
                        ) {
                            scheduleActions(schedule)
                        } message: {
                            // Every row acts on the schedule's next date, which
                            // the menu names like upstream ScheduledTransactionMenuModal.
                            if let nextDate = schedule.nextDate {
                                Text(Transaction.formattedDate(from: nextDate.yyyymmdd, style: .long))
                            }
                        }
                    }
                }
            }
        }
    }
}

#if DEBUG
struct ScheduleRowUITestFixture: View {
    var upcoming = false
    @AppStorage("showUpcomingScheduledTransactions") private var showUpcomingSchedules = true
    private let schedule = ScheduleSummary(
        id: "fixture", name: "Rent", ruleId: nil,
        nextDate: DayDate(year: 2026, month: 10, day: 1), nextDateRowId: nil,
        baseNextDateTs: nil, accountId: nil, payeeId: nil,
        amount: .fixed(-120_000), amountOp: .isApprox, dateOp: nil,
        dateCondition: .recurring(RecurConfig(json: [
            "frequency": "monthly", "start": "2026-09-03",
        ])!), postsTransaction: false, completed: false,
        customUpcomingLength: nil, sortOrder: nil, isCustom: false,
        conditionsJSON: nil, actionsJSON: nil, categoryId: nil
    )

    var body: some View {
        if upcoming {
            NavigationStack {
                List {
                    if showUpcomingSchedules {
                        UpcomingScheduleSections(entries: [
                            UpcomingScheduleEntry(schedule: schedule, date: DayDate(year: 2026, month: 10, day: 1), runningBalance: nil),
                        ])
                    }
                }
                .toolbar {
                    ToolbarItem(placement: .primaryAction) {
                        UpcomingSchedulesVisibilityToggle()
                    }
                }
                .onAppear {
                    if CommandLine.arguments.contains("-resetScheduleRegisterPreferences") {
                        UserDefaults.standard.set(true, forKey: "showUpcomingScheduledTransactions")
                        UserDefaults.standard.set(true, forKey: "upcomingScheduledTransactionsExpanded")
                    }
                }
            }
        } else {
            ScheduleRow(
                schedule: schedule, status: .upcoming,
                accountName: "Checking", payeeName: "Landlord"
            )
            .padding()
        }
    }
}
#endif

#Preview {
    NavigationStack {
        SchedulesListView()
            .environmentObject(BudgetStore.previewInstance())
    }
}
