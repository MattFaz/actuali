import SwiftUI

/// A dedicated calendar dashboard for scheduled transactions and credit card bill cycles.
struct BillsCalendarView: View {
    @EnvironmentObject private var budgetStore: BudgetStore
    // Observed directly: a tile-only save changes no schedule, so nothing else republishes.
    @ObservedObject private var iconStore = AccountIconCustomizationStore.shared
    @Environment(\.locale) private var locale
    @Environment(\.calendar) private var calendar

    @State private var selectedYear: Int = DayDate.today().year
    @State private var selectedMonth: Int = DayDate.today().month
    @State private var tabMode: BillsTabMode = .recurring
    @State private var activeFilter: BillFilter = .upcoming
    @State private var accountFilter: BillAccountFilter = .all
    @State private var selectedDate: DayDate? = nil

    @State private var editingSchedule: ScheduleSummary? = nil
    @State private var isAddingSchedule: Bool = false
    @State private var showingCreditCardsSetup: Bool = false
    @State private var actionError: String? = nil
    @State private var pendingDelete: ScheduleSummary? = nil
    @State private var showingUpcomingBreakdown: Bool = false

    private var today: DayDate {
        DayDate.today()
    }

    private var monthKey: String {
        String(format: "%04d-%02d", selectedYear, selectedMonth)
    }

    private var monthTitle: String {
        MonthPicker.title(for: monthKey)
    }

    private func shiftMonth(by delta: Int) {
        let currentDay = DayDate(year: selectedYear, month: selectedMonth, day: 1)
        let shifted = currentDay.adding(months: delta)
        selectedYear = shifted.year
        selectedMonth = shifted.month
        selectedDate = nil
    }

    // MARK: - Computed Items

    private var rawItems: [BillCalendarItem] {
        switch tabMode {
        case .recurring:
            return BillsCalendarEngine.itemsForSchedules(
                schedules: budgetStore.schedules,
                statuses: budgetStore.scheduleStatuses,
                paymentDates: budgetStore.schedulePaymentDates,
                accounts: budgetStore.accounts,
                payees: budgetStore.payees,
                categoryGroups: budgetStore.categoryGroups,
                year: selectedYear,
                month: selectedMonth,
                today: today
            )
        case .cardBills:
            let cycles = Dictionary(uniqueKeysWithValues: budgetStore.accounts.compactMap { acc -> (String, CreditCardCycle)? in
                guard let cycle = budgetStore.activeCreditCardCycle(for: acc.id) else { return nil }
                return (acc.id, cycle)
            })
            return BillsCalendarEngine.itemsForCreditCards(
                accounts: budgetStore.accounts,
                cycles: cycles,
                configs: budgetStore.creditCardConfigs,
                statementDues: budgetStore.creditCardStatementDues,
                schedules: budgetStore.schedules,
                year: selectedYear,
                month: selectedMonth,
                today: today
            )
        }
    }

    /// Device week start as 0 = Sunday ... 6 = Saturday, the index convention the
    /// Reports calendar helper takes. Follows the system date picker (Bank Sync).
    private var firstDayOfWeekIdx: Int {
        calendar.firstWeekday - 1
    }

    private var weekdaySymbols: [String] {
        CalendarWidgetFormatting.weekdaySymbols(
            locale: locale,
            firstDayOfWeekIdx: firstDayOfWeekIdx
        )
    }

    private func run(_ operation: @escaping () async throws -> Void) {
        Task {
            do { try await operation() }
            catch { actionError = error.localizedDescription }
        }
    }

    // MARK: - View Body

    var body: some View {
        // Scopes the grid and summary too, not just the list, so tracking accounts stop cluttering the calendar.
        let items = BillsCalendarEngine.filter(items: rawItems, account: accountFilter, accounts: budgetStore.accounts)
        let itemsByDate = Dictionary(grouping: items, by: \.date)
        let summary = BillsCalendarEngine.summarize(items: items)
        let emojis = iconStore.scheduleEmojis(for: budgetStore.currentBudgetId)
        let tints = iconStore.scheduleTints(for: budgetStore.currentBudgetId)
        let filtered = BillsCalendarEngine.filter(
            items: items, filter: activeFilter, selectedDate: selectedDate
        )

        ScrollView {
            VStack(spacing: 16) {
                // Mode switcher (Recurring vs Card Bills)
                Picker("Mode", selection: $tabMode) {
                    ForEach(BillsTabMode.allCases) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)
                .onChange(of: tabMode) { _, _ in
                    selectedDate = nil
                }

                // Month Navigation & Cleared Counter
                HStack {
                    HStack(spacing: 8) {
                        Button {
                            shiftMonth(by: -1)
                        } label: {
                            Image(systemName: "chevron.left")
                                .font(.body.weight(.semibold))
                                .foregroundStyle(.primary)
                        }
                        .accessibilityLabel("Previous Month")

                        Text(monthTitle)
                            .font(.title3.weight(.bold))

                        Button {
                            shiftMonth(by: 1)
                        } label: {
                            Image(systemName: "chevron.right")
                                .font(.body.weight(.semibold))
                                .foregroundStyle(.primary)
                        }
                        .accessibilityLabel("Next Month")
                    }

                    Spacer()

                    if summary.totalCount > 0 {
                        Text(String(format: String(localized: "Cleared %lld / %lld"), Int64(summary.clearedCount), Int64(summary.totalCount)))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal)

                // Calendar Grid
                calendarGridSection(itemsByDate: itemsByDate, emojis: emojis, tints: tints)
                    .padding(.horizontal)

                // Summary Stats Strip
                summaryStripSection(summary: summary)
                    .padding(.horizontal)

                // Filter Pills
                filterPillsSection

                // Cards List Section
                cardsListSection(items: filtered, emojis: emojis, tints: tints)
                    .padding(.horizontal)
            }
            .padding(.vertical, 8)
        }
        // Lays out its own edges, so it opts out of the root side margin.
        .contentMargins(.horizontal, 0, for: .scrollContent)
        .navigationTitle("Bills")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    if tabMode == .recurring {
                        isAddingSchedule = true
                    } else {
                        showingCreditCardsSetup = true
                    }
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel(tabMode == .recurring ? "Add Schedule" : "Configure Cards")
            }
        }
        .refreshable {
            await budgetStore.loadSchedules()
        }
        .onChange(of: budgetStore.accounts) { _, accounts in
            accountFilter = accountFilter.resolved(in: accounts)
        }
        .sheet(isPresented: $isAddingSchedule) {
            NavigationStack {
                ScheduleEditView(budgetStore: budgetStore)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Cancel") { isAddingSchedule = false }
                        }
                    }
            }
        }
        .sheet(item: $editingSchedule) { schedule in
            NavigationStack {
                ScheduleEditView(editing: schedule, budgetStore: budgetStore)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Cancel") { editingSchedule = nil }
                        }
                    }
            }
        }
        .sheet(isPresented: $showingCreditCardsSetup) {
            NavigationStack {
                CreditCardsSettingsView()
                    .environmentObject(budgetStore)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { showingCreditCardsSetup = false }
                        }
                    }
            }
        }
        .confirmationDialog(
            pendingDelete.map { _ in "Delete this schedule?" } ?? "",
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
            Button("Delete Schedule", role: .destructive) {
                guard let schedule = pendingDelete else { return }
                run { try await budgetStore.deleteSchedule(schedule) }
            }
        } message: {
            Text("Transactions this schedule already created are kept.")
        }
        .alert("Action Failed", isPresented: Binding(
            get: { actionError != nil },
            set: {
                if !$0 {
                    actionError = nil
                }
            }
        )) {
            Button("OK", role: .cancel) { actionError = nil }
        } message: {
            Text(actionError ?? "")
        }
    }

    // MARK: - Calendar Grid

    /// Wider than this the tiles would grow past about 64 x 74 pt on an iPad, so the grid stops
    /// growing; an iPhone is narrower and unaffected.
    private static let gridMaxWidth: CGFloat = 480

    private func calendarGridSection(
        itemsByDate: [DayDate: [BillCalendarItem]], emojis: [String: String], tints: [String: CatppuccinAccent]
    ) -> some View {
        VStack(spacing: 8) {
            // Weekday symbols
            HStack(spacing: 0) {
                ForEach(Array(weekdaySymbols.enumerated()), id: \.offset) { _, symbol in
                    Text(symbol)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                }
            }

            let leadingOffset = BillsCalendarEngine.leadingEmptyDays(
                year: selectedYear,
                month: selectedMonth,
                firstDayOfWeekIdx: firstDayOfWeekIdx
            )
            let days = BillsCalendarEngine.daysInMonth(year: selectedYear, month: selectedMonth)
            let columns = Array(repeating: GridItem(.flexible(), spacing: 4), count: 7)

            LazyVGrid(columns: columns, spacing: 4) {
                // Faint tiles with no number, so the grid reads as one tile field.
                ForEach(0..<leadingOffset, id: \.self) { _ in
                    BillsCalendarTile.shape
                        .fill(BillsCalendarDayCell.faintFill)
                        .accessibilityHidden(true)
                }

                ForEach(days, id: \.yyyymmdd) { day in
                    BillsCalendarDayCell(
                        day: day,
                        isToday: day == today,
                        isSelected: selectedDate == day,
                        items: itemsByDate[day] ?? [],
                        emojis: emojis,
                        tints: tints,
                        onTap: {
                            if selectedDate == day {
                                selectedDate = nil
                            } else {
                                selectedDate = day
                            }
                        }
                    )
                }
            }
        }
        .frame(maxWidth: Self.gridMaxWidth)
        .padding(12)
        .frame(maxWidth: .infinity)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
    }

    // MARK: - Summary Strip

    private func summaryStripSection(summary: BillsMonthSummary) -> some View {
        let hasIncome = summary.upcomingIncome > 0
        let upcomingTitle = hasIncome
            ? (summary.upcomingNet >= 0
                ? String(localized: "Net to Cover")
                : String(localized: "Net Surplus"))
            : String(localized: "Upcoming")
        // displaySpentCaption keeps the mask and adds "+" only for an inflow / surplus.
        let upcomingText = hasIncome
            ? budgetStore.displaySpentCaption(-summary.upcomingNet)
            : budgetStore.displayBalance(summary.upcomingBills)

        return HStack(spacing: 12) {
            summaryMetric(
                title: upcomingTitle,
                text: upcomingText,
                color: .primary,
                accessory: hasIncome ? {
                    AnyView(
                        Button {
                            showingUpcomingBreakdown = true
                        } label: {
                            Image(systemName: "info.circle")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(String(localized: "Upcoming Breakdown"))
                        .accessibilityIdentifier("billsCalendar.upcomingBreakdownButton")
                    )
                } : nil
            )
            .contentShape(Rectangle())
            .onTapGesture {
                if hasIncome {
                    showingUpcomingBreakdown = true
                }
            }
            .popover(isPresented: $showingUpcomingBreakdown, arrowEdge: .top) {
                upcomingBreakdownPopover(summary: summary)
                    .presentationCompactAdaptation(.popover)
            }

            Divider().frame(height: 24)
            summaryMetric(
                title: String(localized: "Overdue"),
                text: budgetStore.displayBalance(summary.overdueTotal),
                color: .red
            )
            Divider().frame(height: 24)
            summaryMetric(
                title: String(localized: "Paid"),
                text: budgetStore.displayBalance(summary.paidTotal),
                color: .green
            )
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
        .padding(.horizontal, 16)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
    }

    private func upcomingBreakdownPopover(summary: BillsMonthSummary) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(String(localized: "Upcoming Breakdown"))
                .font(.headline)

            VStack(spacing: 10) {
                HStack {
                    Label(String(localized: "Bills Due"), systemImage: "arrow.down.circle.fill")
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(budgetStore.displayBalance(summary.upcomingBills))
                        .monospacedDigit()
                        .fontWeight(.medium)
                }

                HStack {
                    Label(String(localized: "Expected Income"), systemImage: "arrow.up.circle.fill")
                        .foregroundStyle(.green)
                    Spacer()
                    // displaySpentCaption keeps the mask and adds "+" only when unmasked.
                    Text(budgetStore.displaySpentCaption(summary.upcomingIncome))
                        .monospacedDigit()
                        .fontWeight(.medium)
                        .foregroundStyle(.green)
                }

                Divider()

                HStack {
                    Text(summary.upcomingNet >= 0
                        ? String(localized: "Net to Cover")
                        : String(localized: "Net Surplus"))
                        .fontWeight(.semibold)
                    Spacer()
                    Text(budgetStore.displaySpentCaption(-summary.upcomingNet))
                        .monospacedDigit()
                        .fontWeight(.bold)
                        .foregroundStyle(summary.upcomingNet >= 0 ? Color.primary : Color.green)
                }
            }
            .font(.subheadline)
        }
        .padding(16)
        .frame(minWidth: 260)
    }

    private func summaryMetric(
        title: String,
        text: String,
        color: Color,
        accessory: (() -> AnyView)? = nil
    ) -> some View {
        HStack(spacing: 6) {
            Circle()
                .fill(color)
                .frame(width: 8, height: 8)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(title)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    accessory?()
                }
                Text(text)
                    .font(.subheadline.weight(.semibold))
                    .monospacedDigit()
                    .lineLimit(1)
                    // A third of the strip can't fit "USD 1,872.99" or "+USD 500.00"
                    // at full size, so shrink to fit instead of truncating the headline.
                    .minimumScaleFactor(0.8)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Filter Pills

    /// Scrolls rather than squeezes: the four status pills, a named account scope, and
    /// the Day chip together overflow a 402 pt wide phone, which made the pill labels wrap.
    private var filterPillsSection: some View {
        ScrollView(.horizontal) {
            filterPillsRow
                .padding(.horizontal)
        }
        .scrollIndicators(.hidden)
    }

    private var filterPillsRow: some View {
        HStack(spacing: 8) {
            ForEach(BillFilter.allCases) { filter in
                Button {
                    activeFilter = filter
                } label: {
                    Text(filter.label)
                        .filterChip(isSelected: activeFilter == filter, unselectedFill: Color(uiColor: .tertiarySystemFill))
                }
                .buttonStyle(.plain)
            }

            accountFilterMenu

            if selectedDate != nil {
                Button {
                    selectedDate = nil
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "xmark.circle.fill")
                        Text(String(format: String(localized: "Day %lld"), Int64(selectedDate!.day)))
                    }
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var accountFilterLabel: String? {
        switch accountFilter {
        case .all: nil
        case .onBudget: String(localized: "On Budget")
        case .offBudget: String(localized: "Off Budget")
        case .account(let id): budgetStore.accounts.first { $0.id == id }?.name
        }
    }

    private var accountFilterMenu: some View {
        let isActive = accountFilter != .all
        return Menu {
            Picker("Account", selection: $accountFilter) {
                Section {
                    Text("All Accounts").tag(BillAccountFilter.all)
                    Text("On Budget").tag(BillAccountFilter.onBudget)
                    Text("Off Budget").tag(BillAccountFilter.offBudget)
                }
                Section {
                    ForEach(budgetStore.accounts.filter { !$0.closed }) { account in
                        Text(account.name).tag(BillAccountFilter.account(account.id))
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "line.3.horizontal.decrease")
                if let accountFilterLabel {
                    Text(accountFilterLabel)
                        .lineLimit(1)
                        .frame(maxWidth: 160)
                }
            }
            .filterChip(isSelected: isActive, unselectedFill: Color(uiColor: .tertiarySystemFill))
        }
        .accessibilityLabel("Account")
        .accessibilityValue(accountFilterLabel ?? String(localized: "All Accounts"))
        .accessibilityIdentifier("billsCalendar.accountFilter")
    }

    // MARK: - Cards List

    @ViewBuilder
    private func cardsListSection(
        items: [BillCalendarItem], emojis: [String: String], tints: [String: CatppuccinAccent]
    ) -> some View {
        if items.isEmpty {
            VStack(spacing: 12) {
                Image(systemName: "calendar.badge.checkmark")
                    .font(.largeTitle)
                    .foregroundStyle(.secondary)
                    .padding(.top, 24)
                Text(tabMode == .recurring ? String(localized: "No Schedules Due") : String(localized: "No Card Bills Due"))
                    .font(.headline)
                Text(selectedDate != nil ? "No items scheduled for this date." : "No transactions match the selected filter.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 20)
        } else {
            LazyVStack(spacing: 10) {
                ForEach(items) { item in
                    BillCardView(
                        item: item,
                        style: BillTileStyle(item: item, emojis: emojis, tints: tints),
                        budgetStore: budgetStore,
                        onEdit: {
                            if let summary = item.scheduleSummary {
                                editingSchedule = summary
                            } else {
                                showingCreditCardsSetup = true
                            }
                        },
                        onPost: { todayOnly in
                            if let summary = item.scheduleSummary {
                                run { try await budgetStore.postScheduleTransaction(summary, today: todayOnly) }
                            }
                        },
                        onSkip: {
                            if let summary = item.scheduleSummary {
                                run { try await budgetStore.skipScheduleNextDate(summary) }
                            }
                        },
                        onDelete: {
                            if let summary = item.scheduleSummary {
                                pendingDelete = summary
                            }
                        }
                    )
                }
            }
        }
    }
}

// MARK: - Calendar Day Cell

/// A day's tile outline: about 0.86 wide for its height, like the mockup.
enum BillsCalendarTile {
    static let aspectRatio: CGFloat = 0.86
    static let shape = RoundedRectangle(cornerRadius: 9)
}

struct BillsCalendarDayCell: View {
    static let faintFill = Color(uiColor: .tertiarySystemGroupedBackground)

    let day: DayDate
    let isToday: Bool
    let isSelected: Bool
    let items: [BillCalendarItem]
    var emojis: [String: String] = [:]
    var tints: [String: CatppuccinAccent] = [:]
    let onTap: () -> Void

    @Environment(\.locale) private var locale

    /// The tile shows the FIRST item in `BillsCalendarEngine`'s day order, and reads overdue when
    /// ANY item on the day is missed.
    private var style: BillTileStyle? {
        BillTileStyle.day(items, emojis: emojis, tints: tints)
    }

    var body: some View {
        let style = style
        Button(action: onTap) {
            BillsCalendarTile.shape
                .fill(style?.fill ?? Self.faintFill)
                .aspectRatio(BillsCalendarTile.aspectRatio, contentMode: .fit)
                .overlay { glyph(style) }
                .overlay(alignment: .bottomTrailing) { dayNumber(style) }
                .overlay { outline }
                .overlay(alignment: .topTrailing) { countBadge }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // Past the largest regular size the tile can't hold more text, so it stops growing.
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .accessibilityLabel(Self.accessibilityLabel(day: day, items: items, locale: locale))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("billsCalendar.day.\(day.yyyymmdd)")
    }

    @ViewBuilder
    private func glyph(_ style: BillTileStyle?) -> some View {
        if let style {
            let font: Font = style.emoji == nil ? .body.weight(.bold) : .title3
            Text(verbatim: style.glyph)
                .font(font)
                .foregroundStyle(style.glyphColor)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
        }
    }

    private func dayNumber(_ style: BillTileStyle?) -> some View {
        let weight: Font.Weight = style?.isOverdue == true ? .bold : .regular
        return Text(verbatim: String(day.day))
            .font(.caption2.weight(weight))
            .foregroundStyle(dayNumberColor(style))
            .padding(.trailing, 4)
            .padding(.bottom, 2)
    }

    @ViewBuilder
    private var outline: some View {
        if isToday {
            BillsCalendarTile.shape.strokeBorder(.tint, lineWidth: 2)
        }
        if isSelected {
            BillsCalendarTile.shape.strokeBorder(Color.primary, lineWidth: 2.5)
        }
    }

    @ViewBuilder
    private var countBadge: some View {
        if items.count >= 2 {
            Text(verbatim: String(items.count))
                .font(.caption2.weight(.bold))
                .foregroundStyle(Color.black)
                .frame(minWidth: 17, minHeight: 17)
                .padding(.horizontal, 2)
                .background(Color.white, in: Capsule())
                .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
                .offset(x: 4, y: -5)
        }
    }

    private func dayNumberColor(_ style: BillTileStyle?) -> Color {
        if let red = style?.overdueDayColor {
            return red
        }
        return items.isEmpty ? Color(uiColor: .tertiaryLabel) : Color.secondary
    }

    /// The full date, how many items fall on it and their names; never the glyph.
    nonisolated static func accessibilityLabel(day: DayDate, items: [BillCalendarItem], locale: Locale) -> String {
        let date = day.utcDate.formatted(Date.FormatStyle(date: .complete, time: .omitted, locale: locale, timeZone: .gmt))
        let names = items.map(\.title).joined(separator: ", ")
        if items.isEmpty {
            return String(format: String(localized: "%@, no bills"), date)
        }
        return String(localized: "\(items.count) bills on \(date): \(names)")
    }
}

// MARK: - Bill Card Row

struct BillCardView: View {
    let item: BillCalendarItem
    let style: BillTileStyle
    let budgetStore: BudgetStore
    let onEdit: () -> Void
    let onPost: (_ todayOnly: Bool) -> Void
    let onSkip: () -> Void
    let onDelete: () -> Void

    var body: some View {
        Button(action: onEdit) {
            HStack(spacing: 12) {
                // Leading glyph: the schedule's emoji, else its monogram, on its soft tint.
                Circle()
                    .fill(style.fill)
                    .frame(width: 40, height: 40)
                    .overlay {
                        Text(verbatim: style.glyph)
                            .font(.system(size: style.emoji == nil ? 17 : 19, weight: .bold))
                            .foregroundStyle(style.glyphColor)
                    }
                    .accessibilityHidden(true)

                // Main Info
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.title)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Color.primary)
                        .lineLimit(1)

                    HStack(spacing: 4) {
                        if item.isCreditCard {
                            // The bill (statement remaining due), labeled so it
                            // can't be read as the card's total balance (GH #535).
                            // Paid statements show the plain amount again — the
                            // row's status text already says "Paid".
                            Text(CreditCardCycle.billAmountText(
                                dueLabel: String(localized: "Due"),
                                amount: budgetStore.displayBalance(item.status == .paid ? item.amount : -item.amount),
                                isPaid: item.status == .paid
                            ))
                            .font(.subheadline)
                            .monospacedDigit()
                            .foregroundStyle(Color.primary)
                        } else {
                            Text(budgetStore.displayBalance(item.amount))
                                .font(.subheadline)
                                .monospacedDigit()
                                .foregroundStyle(item.amount > 0 ? Color.green : Color.primary)
                        }

                        Text("•")
                            .foregroundStyle(.secondary)

                        Text(item.relativeDueText)
                            .font(.caption)
                            .foregroundStyle(item.status.tint)
                    }

                    if let sub = subtitleText {
                        Text(sub)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }

                Spacer()

                // Trailing Calendar Date Badge (e.g. 07 SEP)
                VStack(spacing: 0) {
                    Text(item.dayString)
                        .font(.subheadline.weight(.bold))
                        .monospacedDigit()
                        .foregroundStyle(Color.primary)
                    Text(item.monthAbbreviation)
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(Color.red)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(Color(uiColor: .tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 8))
            }
            .padding(12)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
        }
        .buttonStyle(.plain)
        .contextMenu {
            if let schedule = item.scheduleSummary, !schedule.completed {
                if item.isCurrentScheduleOccurrence {
                    Button {
                        onPost(false)
                    } label: {
                        Label("Post Transaction", systemImage: "plus.circle")
                    }

                    Button {
                        onPost(true)
                    } label: {
                        Label("Post Transaction Today", systemImage: "calendar.badge.plus")
                    }

                    if schedule.isRecurring {
                        Button {
                            onSkip()
                        } label: {
                            Label("Skip Occurrence", systemImage: "forward.end")
                        }
                    }
                }

                Divider()

                Button {
                    onEdit()
                } label: {
                    Label("Edit Schedule", systemImage: "pencil")
                }

                Button(role: .destructive) {
                    onDelete()
                } label: {
                    Label("Delete Schedule", systemImage: "trash")
                }
            } else if item.isCreditCard {
                Button {
                    onEdit()
                } label: {
                    Label("Configure Credit Cards", systemImage: "gearshape")
                }
            }
        }
    }

    private var subtitleText: String? {
        let parts = [item.categoryName, item.accountName].compactMap(\.self).filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: " • ")
    }
}
