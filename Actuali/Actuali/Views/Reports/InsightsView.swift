import Charts
import SwiftUI

/// Insights: ready-made reports worked out on this device (`InsightsEngine`),
/// shown on the Reports tab in place of the Actual dashboards when chosen.
struct InsightsView: View {
    enum Page: String, CaseIterable, Identifiable {
        case overview, spending, trends, netWorth, saved

        var id: Self {
            self
        }

        var title: LocalizedStringKey {
            switch self {
            case .overview: "Overview"
            case .spending: "Spending"
            case .trends: "Trends"
            case .netWorth: "Net Worth"
            case .saved: "Saved"
            }
        }
    }

    private struct Request: Equatable {
        let database: ObjectIdentifier?
        let version: Int
        let today: DayDate
        let monthStartRule: MonthStartRule
        let budgetEdits: Int
    }

    /// What the pages show. The page itself isn't part of it: every page is
    /// worked out at once, so switching pages is instant.
    private struct Query: Equatable {
        let period: InsightsPeriod
        let groupBy: InsightsGroupBy
        let trendCategory: String?
        let generation: Int
    }

    private struct SavedQuery: Equatable {
        let reports: [SavedReport]
        let generation: Int
    }

    /// What the page on screen shows, worked out off the main actor.
    struct Snapshot: Sendable {
        var overview: InsightsOverview?
        var spending: InsightsSpending?
        var trendChoices: [InsightsSlice] = []
        var trend: InsightsTrend?
        var heatmap: [InsightsDay] = []
        var payees: [InsightsSlice] = []
        var netWorth: InsightsNetWorth?
        var forecast: InsightsForecast?
    }

    @EnvironmentObject private var store: BudgetStore
    @Environment(\.sideMargin) private var sideMargin
    let onShowDashboards: () -> Void

    @State private var page = Page.overview
    @State private var chips = ScrollPosition(idType: Page.self)
    @State private var period = InsightsPeriod.thisMonth
    @State private var groupBy = InsightsGroupBy.category
    @State private var trendCategory: String?
    @State private var engine: InsightsEngine?
    /// This month's budget, for covering or topping up from the pace rows.
    @State private var budgetMonth: BudgetMonth?
    @State private var drill: InsightsDrill?
    // Presented from here, not from a card: a lazy stack drops cards that
    // scroll far away, and their sheets with them.
    @State private var details: CategoryBudget?
    @State private var transfer: BudgetTransferContext?
    /// Bumped as either sheet closes: a budget edit doesn't move the store's
    /// `dataVersion`, and a stale row would offer the same cover again.
    @State private var budgetEdits = 0
    @State private var generation = 0
    @State private var snapshot: Snapshot?
    @State private var loadError: String?
    @State private var saved = SavedReportList()
    @State private var savedResults: [String: SavedReportResult] = [:]
    /// The report in the editor: a saved one, or a new one not in `saved`.
    @State private var editing: SavedReport?
    @State private var deleting: SavedReport?

    private var request: Request {
        Request(database: store.databaseForLogger.map(ObjectIdentifier.init), version: store.dataVersion, today: .today(),
                monthStartRule: store.monthStartRule, budgetEdits: budgetEdits)
    }

    private var query: Query {
        Query(period: period, groupBy: groupBy, trendCategory: trendCategory, generation: generation)
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                if let loadError {
                    ContentUnavailableView("Could not load reports", systemImage: "exclamationmark.triangle",
                                           description: Text(loadError))
                } else if let snapshot, let engine {
                    content(snapshot, today: engine.today)
                } else {
                    ProgressView().frame(maxWidth: .infinity, minHeight: 240)
                }
            }
            .padding(.vertical)
        }
        // Each page opens at its top, not wherever the last one was left.
        .id(page)
        // On the page itself, before the bar goes on, so the bar's chip strip
        // (a scroll view too) doesn't take the pull.
        .refreshable { await store.sync() }
        // Pinned like the transactions list's filter strip: the page scrolls
        // under the system's scroll edge effect and the controls float on glass.
        .pinnedBar(edge: .top) { bar }
        .navigationDestination(item: $drill) { InsightsTransactionsList(title: $0.title, ids: $0.ids) }
        .sheet(item: $details, onDismiss: budgetSheetClosed) { CategoryBudgetDetailSheet(category: $0) }
        .sheet(item: $transfer, onDismiss: budgetSheetClosed) { BudgetTransferSheet(context: $0) }
        .task(id: request) { await load(request) }
        .task(id: query) { await compute(query) }
        .task(id: SavedQuery(reports: saved.reports, generation: generation)) { await computeSaved(saved.reports) }
        .sheet(item: $editing) { report in
            SavedReportEditor(report: report, isNew: !saved.reports.contains { $0.id == report.id }) { edited in
                try await store.saveInsightsReport(edited)
                await reloadSaved()
            }
        }
        .alert("Delete this report?", isPresented: Binding(get: { deleting != nil }, set: {
            if !$0 {
                deleting = nil
            }
        }),
        presenting: deleting) { report in
            Button("Delete", role: .destructive) { change { try await store.deleteInsightsReport(id: report.id) } }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("It’s deleted from every device that uses this budget.")
        }
    }

    // MARK: - Bar

    private var bar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Insights").font(.title2.bold())
                Spacer()
                // One glass capsule for both, like a navigation bar's group.
                HStack(spacing: 0) {
                    if page != .netWorth, page != .saved {
                        Menu {
                            Picker("Period", selection: $period) {
                                ForEach(InsightsPeriod.allCases) { Text(Self.title(of: $0)).tag($0) }
                            }
                        } label: {
                            Label("Period", systemImage: "calendar")
                                .labelStyle(.iconOnly)
                                .frame(width: 44, height: 44)
                        }
                        .accessibilityIdentifier("insights.period")
                    }
                    Menu {
                        Button("Show Actual dashboards", systemImage: "square.grid.2x2", action: onShowDashboards)
                            .accessibilityIdentifier("insights.showDashboards")
                    } label: {
                        Label("More", systemImage: "ellipsis")
                            .labelStyle(.iconOnly)
                            .frame(width: 44, height: 44)
                    }
                    .accessibilityIdentifier("insights.more")
                }
                .foregroundStyle(.primary)
                .padding(.horizontal, 4)
                .glassOnIOS26(in: Capsule()) { $0 }
            }
            .padding(.horizontal, sideMargin)
            .padding(.top, 4)
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    ForEach(Page.allCases) { item in
                        Button {
                            page = item
                        } label: {
                            Text(item.title).filterChip(isSelected: page == item)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("insights.page.\(item.rawValue)")
                        .accessibilityAddTraits(page == item ? .isSelected : [])
                    }
                }
                .scrollTargetLayout()
                .padding(.vertical, 8)
            }
            .scrollIndicators(.hidden)
            .scrollPosition($chips)
            // A chip picked at the edge comes fully into view.
            .onChange(of: page) { _, page in
                withAnimation { chips.scrollTo(id: page, anchor: .center) }
            }
        }
    }

    static func title(of period: InsightsPeriod) -> LocalizedStringKey {
        switch period {
        case .thisMonth: "This month"
        case .lastThreeMonths: "Last 3 months"
        case .yearToDate: "Year to date"
        }
    }

    static func title(of groupBy: InsightsGroupBy) -> LocalizedStringKey {
        switch groupBy {
        case .category: "Category"
        case .group: "Group"
        case .payee: "Payee"
        case .tag: "Tag"
        case .account: "Account"
        }
    }

    // MARK: - Loading

    /// Category Details works on the month the store has loaded, which is the
    /// one the Budget tab was left on.
    private func openDetails(_ category: CategoryBudget) {
        details = category
        if store.currentBudgetMonth?.month != category.month {
            Task { await store.fetchBudgetMonth(category.month) }
        }
    }

    /// The sheets leave this month loaded in the store. Gives the Budget tab
    /// its own month back, or it would show this month's amounts under another
    /// month's title.
    private func budgetSheetClosed() {
        budgetEdits += 1
        guard let month = store.lastViewedBudgetMonth, month != store.currentBudgetMonth?.month else { return }
        Task { await store.fetchBudgetMonth(month) }
    }

    private func load(_ request: Request) async {
        guard let database = store.databaseForLogger else { return }
        do {
            let budgetMonths = try await database.fetchBudgetMonths()
            let month = budgetMonths.monthKey(of: request.today.yyyymmdd)
            let thisMonth = try await database.fetchBudgetMonth(month: month)
            let budget = thisMonth.categoryBudgets
            let schedules = try await database.fetchForecastSchedules()
            let transactions = try await database.fetchTransactionsForReports()
            try Task.checkCancellation()
            let transferAccounts = Dictionary(store.payees.compactMap { payee in payee.transferAccountId.map { (payee.id, $0) } },
                                              uniquingKeysWith: { first, _ in first })
            // Six weeks covers this week's bills and the rest of the month.
            let horizon = request.today.adding(days: 42)
            let data = InsightsData(
                transactions: transactions,
                accounts: store.accounts,
                categories: store.categoryGroups.flatMap(\.categories),
                groupNames: Dictionary(store.categoryGroups.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first }),
                budget: budget,
                schedules: schedules.compactMap { schedule in
                    guard let amount = schedule.amount?.postAmount else { return nil }
                    return InsightsSchedule(
                        id: schedule.id, accountId: schedule.accountId,
                        transferAccountId: schedule.payeeId.flatMap { transferAccounts[$0] }, amount: amount,
                        dates: BalanceForecastEngine.occurrenceDates(for: schedule, endDate: horizon)
                            .filter { $0 >= request.today }
                    )
                },
                today: request.today,
                monthStartRule: request.monthStartRule,
                budgetMonths: budgetMonths
            )
            let built = try await ReportComputation.compute(transactions: []) { _ in InsightsEngine(data: data) }
            // Read last, so a report saved while the engine was built isn't undone.
            let reports = try await store.fetchInsightsReports()
            guard request == self.request else { return }
            engine = built
            budgetMonth = thisMonth
            saved = reports
            loadError = nil
            generation += 1
        } catch is CancellationError {
        } catch {
            guard request == self.request else { return }
            loadError = error.localizedDescription
        }
    }

    private func compute(_ query: Query) async {
        guard let engine else { return }
        do {
            let result = try await ReportComputation.compute(transactions: []) { _ in
                Self.snapshot(engine, query: query)
            }
            guard query == self.query else { return }
            snapshot = result
        } catch {}
    }

    private func computeSaved(_ reports: [SavedReport]) async {
        guard let engine else { return }
        do {
            savedResults = try await ReportComputation.compute(transactions: []) { _ in
                Dictionary(reports.compactMap { report in engine.result(for: report).map { (report.id, $0) } },
                           uniquingKeysWith: { first, _ in first })
            }
        } catch {}
    }

    private func reloadSaved() async {
        if let reports = try? await store.fetchInsightsReports() {
            saved = reports
        }
    }

    /// Changes the saved reports and shows what the budget then holds.
    private func change(_ write: @escaping () async throws -> Void) {
        Task {
            do {
                try await write()
            } catch {
                store.error = error.localizedDescription
            }
            await reloadSaved()
        }
    }

    private nonisolated static func snapshot(_ engine: InsightsEngine, query: Query) -> Snapshot {
        var snapshot = Snapshot()
        snapshot.overview = engine.overview(query.period)
        snapshot.spending = engine.spending(query.period, by: query.groupBy)
        snapshot.trendChoices = engine.trendCategories()
        snapshot.trend = engine.trend(categoryId: query.trendCategory)
        snapshot.heatmap = engine.heatmap(month: engine.today)
        snapshot.payees = engine.topPayees(query.period)
        snapshot.netWorth = engine.netWorth()
        snapshot.forecast = engine.forecast()
        return snapshot
    }

    // MARK: - Pages

    @ViewBuilder
    private func content(_ snapshot: Snapshot, today: DayDate) -> some View {
        switch page {
        case .overview:
            if let overview = snapshot.overview {
                InsightsOverviewPage(overview: overview, period: $period, fixes: fixes)
            }
        case .spending:
            if let spending = snapshot.spending {
                InsightsSpendingPage(spending: spending, groupBy: $groupBy) { drill = $0 }
            }
        case .trends:
            if let trend = snapshot.trend {
                InsightsTrendsPage(trend: trend, choices: snapshot.trendChoices, category: $trendCategory,
                                   heatmap: snapshot.heatmap, payees: snapshot.payees, today: today)
            }
        case .netWorth:
            if let netWorth = snapshot.netWorth, let forecast = snapshot.forecast {
                InsightsNetWorthPage(netWorth: netWorth, forecast: forecast)
            }
        case .saved:
            InsightsSavedPage(
                saved: saved, results: savedResults, today: today, fixes: fixes, open: { drill = $0 }, edit: { editing = $0 },
                move: { report, up in change { try await store.moveInsightsReport(id: report.id, up: up) } },
                delete: { deleting = $0 }
            )
        }
    }

    private var fixes: InsightsPaceFixes {
        InsightsPaceFixes(budgetMonth: budgetMonth, openDetails: openDetails) { transfer = $0 }
    }
}

// MARK: - Shared pieces

extension View {
    /// The dashboard cards' own fill, so Insights sits beside them.
    func insightsCard() -> some View {
        padding()
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
    }

    func insightsHero() -> some View {
        padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
            .heroGlass()
    }
}

struct InsightsMoney: View {
    @EnvironmentObject private var store: BudgetStore
    @Environment(\.locale) private var locale
    let cents: Int
    var signed = false

    var body: some View {
        let text = store.displayBalance(cents, locale: locale)
        Text(verbatim: signed && cents > 0 && !store.hideBalances ? "+" + text : text).monospacedDigit()
    }
}

/// "▲ $12 vs. the period before", coloured by whether the change is good news.
private struct Change: View {
    let cents: Int
    var upIsGood = true

    var body: some View {
        if cents != 0 {
            let good = (cents > 0) == upIsGood
            HStack(spacing: 2) {
                Image(systemName: cents > 0 ? "arrowtriangle.up.fill" : "arrowtriangle.down.fill")
                    .imageScale(.small)
                    .accessibilityHidden(true)
                InsightsMoney(cents: abs(cents))
            }
            .foregroundStyle(good ? .green : .red)
        }
    }
}

private struct SectionTitle: View {
    let title: LocalizedStringKey
    var caption: LocalizedStringKey?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.headline)
            if let caption {
                Text(caption).font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

/// The month a chart selection falls in, as an index into `months`.
private func monthIndex(_ date: Date?, in months: [DayDate]) -> Int? {
    guard let day = date.map(DayDate.init(utc:)) else { return nil }
    return months.firstIndex { $0.year == day.year && $0.month == day.month }
}

/// Colors for a chart's parts, in order.
private let insightsPalette: [Color] = [.accentColor, .orange, .teal, .pink, .indigo, .yellow, .mint, .brown]

/// A bucket's name: the engine leaves its own unnamed for the view to localize.
func bucketName(_ id: String, _ name: String, locale: Locale) -> String {
    switch id {
    case InsightsEngine.uncategorized: String(localized: "Uncategorized", locale: locale)
    case InsightsEngine.noPayee: String(localized: "No payee", locale: locale)
    case InsightsEngine.untagged: String(localized: "Untagged", locale: locale)
    default: name
    }
}

/// Transactions a chart opens.
struct InsightsDrill: Hashable, Identifiable {
    let title: String
    let ids: [String]

    var id: Self {
        self
    }
}

/// Picks the month under a tap (again to clear it), or slides along the
/// months under a sideways drag. Drawn by hand rather than the chart's own
/// selection, which in a scroll view waits for a press; a drag that's mostly
/// up or down is left to the scroll view.
private struct MonthTap: ViewModifier {
    @Binding var selected: Date?

    func body(content: Content) -> some View {
        content
            .animation(.snappy, value: selected)
            .sensoryFeedback(.selection, trigger: selected)
            .chartOverlay { proxy in
                GeometryReader { geometry in
                    Color.clear
                        .contentShape(Rectangle())
                        .onTapGesture { location in
                            guard let month = month(at: location, proxy: proxy, geometry: geometry) else { return }
                            selected = month == selected ? nil : month
                        }
                        .gesture(SidewaysPan { location in
                            selected = month(at: location, proxy: proxy, geometry: geometry) ?? selected
                        })
                }
            }
    }

    /// The first of the month under `location`, so a slide only changes the
    /// selection (and buzzes) as it crosses into another month.
    private func month(at location: CGPoint, proxy: ChartProxy, geometry: GeometryProxy) -> Date? {
        guard let frame = proxy.plotFrame else { return nil }
        let x = min(max(location.x - geometry[frame].origin.x, 0), geometry[frame].width - 1)
        guard let date: Date = proxy.value(atX: x) else { return nil }
        return MonthStartRule.calendar.dateInterval(of: .month, for: date)?.start
    }
}

/// A drag that begins only when it's mostly sideways. A SwiftUI drag either
/// holds the page still under an up or down swipe or loses to its scrolling.
private struct SidewaysPan: UIGestureRecognizerRepresentable {
    let onMove: (CGPoint) -> Void

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let velocity = (recognizer as? UIPanGestureRecognizer)?.velocity(in: recognizer.view) else { return false }
            return abs(velocity.x) > abs(velocity.y)
        }

        func gestureRecognizer(_: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith _: UIGestureRecognizer) -> Bool {
            true
        }
    }

    func makeCoordinator(converter _: CoordinateSpaceConverter) -> Coordinator {
        Coordinator()
    }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.delegate = context.coordinator
        return pan
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        if recognizer.state == .began || recognizer.state == .changed {
            onMove(context.converter.localLocation)
        }
    }
}

/// "November 2026", for the month a chart tap picked.
private struct MonthTitle: View {
    @Environment(\.locale) private var locale
    let month: DayDate

    var body: some View {
        Text(verbatim: month.utcDate.formatted(Date.FormatStyle(locale: locale, timeZone: .gmt).month(.wide).year()))
    }
}

/// The transactions behind a slice, a day or a payee.
private struct InsightsTransactionsList: View {
    @EnvironmentObject private var store: BudgetStore
    let title: String
    let ids: [String]
    @State private var rows: [Transaction]?

    var body: some View {
        List {
            if let rows {
                ForEach(rows) { row in
                    TransactionRow(transaction: row, onToggleCleared: nil)
                        .accessibilityIdentifier("transactionRow.\(row.id)")
                }
            } else {
                ProgressView()
            }
        }
        .navigationTitle(Text(verbatim: title))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .task(id: ids) {
            rows = await (try? store.databaseForLogger?.fetchReportTransactions(ids: ids)) ?? []
        }
    }
}

// MARK: - Overview

private struct InsightsOverviewPage: View {
    let overview: InsightsOverview
    @Binding var period: InsightsPeriod
    let fixes: InsightsPaceFixes

    var body: some View {
        hero
        if !overview.pace.isEmpty {
            InsightsPaceCard(overview: overview, fixes: fixes)
        }
        InsightsCashFlowCard(months: overview.months)
        if !overview.insights.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(Array(overview.insights.enumerated()), id: \.offset) { _, insight in
                    InsightRow(insight: insight, fix: insight.categoryId.flatMap { fixes.fix(for: $0, in: overview) })
                }
            }
            .insightsCard()
            .accessibilityIdentifier("insights.highlights")
        }
    }

    private var hero: some View {
        let flow = overview.cashFlow
        return VStack(alignment: .leading, spacing: 10) {
            Menu {
                Picker("Period", selection: $period) {
                    ForEach(InsightsPeriod.allCases) { Text(InsightsView.title(of: $0)).tag($0) }
                }
            } label: {
                HStack(spacing: 4) {
                    Text(InsightsView.title(of: period)).textCase(.uppercase)
                    Image(systemName: "chevron.down").imageScale(.small)
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
            }
            .accessibilityIdentifier("insights.heroPeriod")
            Text(flow.net >= 0 ? "You kept" : "You spent more than came in")
                .font(.title3.weight(.semibold))
            InsightsMoney(cents: abs(flow.net))
                .font(.system(size: 40, weight: .bold))
                .minimumScaleFactor(0.6)
                .lineLimit(1)
            if let rate = flow.savingsRate, rate > 0 {
                Text("That’s \(rate.formatted(.percent.precision(.fractionLength(0)))) of what came in.")
                    .foregroundStyle(.secondary)
            }
            Divider()
            // One size for all three, the largest that keeps each on one line.
            ViewThatFits(in: .horizontal) {
                ForEach([Font.headline, .subheadline.weight(.semibold), .footnote.weight(.semibold),
                         .caption.weight(.semibold)], id: \.self) { font in
                    stats(flow, font: font)
                }
            }
            Text("Arrows compare with the same days of the period before.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .insightsHero()
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("insights.hero")
    }

    private func stats(_ flow: InsightsCashFlow, font: Font) -> some View {
        HStack(alignment: .top) {
            stat("Income", flow.income, change: flow.income - overview.previousCashFlow.income, upIsGood: true, font: font)
            Spacer(minLength: 8)
            stat("Spent", flow.spent, change: flow.spent - overview.previousCashFlow.spent, upIsGood: false, font: font)
            Spacer(minLength: 8)
            stat("A day", overview.dailyAverage, change: overview.dailyAverage - overview.previousDailyAverage,
                 upIsGood: false, font: font)
        }
    }

    private func stat(_ title: LocalizedStringKey, _ cents: Int, change: Int, upIsGood: Bool, font: Font) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            InsightsMoney(cents: cents).font(font).lineLimit(1)
            Change(cents: change, upIsGood: upIsGood).font(.caption).lineLimit(1)
        }
        .fixedSize()
    }
}

struct InsightsPaceCard: View {
    let overview: InsightsOverview
    let fixes: InsightsPaceFixes

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SectionTitle(title: "Budget pace", caption: "The line marks today.")
            ForEach(overview.pace.prefix(8)) { line in
                PaceRow(line: line, monthShare: Double(overview.dayOfMonth) / Double(overview.daysInMonth),
                        fix: fixes.fix(for: line.categoryId, in: overview)) {
                    fixes.category(line.categoryId).map(fixes.openDetails)
                }
            }
        }
        .insightsCard()
    }
}

struct InsightsCashFlowCard: View {
    @EnvironmentObject private var store: BudgetStore
    @Environment(\.locale) private var locale
    let months: [InsightsMonthFlow]
    /// A saved report's own period, shown above the months.
    var total: InsightsCashFlow?
    @State private var selected: Date?

    var body: some View {
        let picked = monthIndex(selected, in: months.map(\.month))
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Cash Flow").font(.headline)
                if let total {
                    InsightsMoney(cents: total.net, signed: true).font(.title2.bold())
                    amounts(total).padding(.bottom, 6)
                }
                if let picked {
                    HStack(spacing: 4) {
                        MonthTitle(month: months[picked].month).fontWeight(.semibold)
                        Text(verbatim: "·")
                        amounts(months[picked].flow)
                    }
                    .font(.caption)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                } else {
                    Text("The last 6 months").font(.caption).foregroundStyle(.secondary)
                }
            }
            Chart {
                ForEach(Array(months.enumerated()), id: \.offset) { index, month in
                    BarMark(x: .value("Month", month.month.utcDate, unit: .month),
                            y: .value("Amount", Double(month.flow.income) / 100))
                        .foregroundStyle(by: .value("Kind", String(localized: "Income", locale: locale)))
                        .position(by: .value("Kind", String(localized: "Income", locale: locale)))
                        .opacity(picked == nil || picked == index ? 1 : 0.35)
                    BarMark(x: .value("Month", month.month.utcDate, unit: .month),
                            y: .value("Amount", Double(month.flow.spent) / 100))
                        .foregroundStyle(by: .value("Kind", String(localized: "Spent", locale: locale)))
                        .position(by: .value("Kind", String(localized: "Spent", locale: locale)))
                        .opacity(picked == nil || picked == index ? 1 : 0.35)
                }
            }
            .modifier(MonthTap(selected: $selected))
            .chartForegroundStyleScale([String(localized: "Income", locale: locale): Color.green,
                                        String(localized: "Spent", locale: locale): Color.accentColor])
            .chartXAxis {
                AxisMarks(values: .stride(by: .month)) {
                    AxisValueLabel(format: .dateTime.month(.abbreviated), centered: true)
                }
            }
            .chartYAxis(store.hideBalances ? .hidden : .automatic)
            .frame(height: 180)
            .accessibilityHidden(true)
        }
        .insightsCard()
    }

    private func amounts(_ flow: InsightsCashFlow) -> some View {
        HStack(spacing: 4) {
            Text("Income")
            InsightsMoney(cents: flow.income)
            Text(verbatim: "·")
            Text("Spent")
            InsightsMoney(cents: flow.spent)
        }
        .font(.caption)
    }
}

private struct InsightRow: View {
    @EnvironmentObject private var store: BudgetStore
    @Environment(\.locale) private var locale
    let insight: Insight
    var fix: PaceFix?

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol)
                .font(.body.weight(.semibold))
                .foregroundStyle(tint)
                .frame(width: 36, height: 36)
                .background(tint.opacity(0.15), in: Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 8) {
                Text(message)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                if let fix {
                    PaceFixButton(fix: fix)
                }
            }
        }
        .accessibilityElement(children: .contain)
    }

    private func amount(_ cents: Int) -> String {
        store.displayBalance(cents, locale: locale)
    }

    private var message: String {
        switch insight {
        case .onPaceToOverspend(_, let name, let date, let over):
            let day = date.utcDate.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted, locale: locale, timeZone: .gmt)
                .month(.abbreviated).day())
            return String(localized: "\(name) runs out around \(day) at this rate, \(amount(over)) over by month end.", locale: locale)
        case .overspent(_, let name, let over):
            return String(localized: "\(name) is \(amount(over)) over budget.", locale: locale)
        case .schedulesDue(let count, let out):
            return String(localized: "\(count) scheduled payments due in the next 7 days, \(amount(out)) in all.", locale: locale)
        case .spendingUp(let name, let delta):
            return String(localized: "\(name) is up \(amount(delta)) on the period before.", locale: locale)
        }
    }

    private var symbol: String {
        switch insight {
        case .onPaceToOverspend: "gauge.with.dots.needle.67percent"
        case .overspent: "exclamationmark.circle"
        case .schedulesDue: "calendar"
        case .spendingUp: "arrow.up.right"
        }
    }

    private var tint: Color {
        switch insight {
        case .overspent: .red
        case .onPaceToOverspend, .spendingUp: .orange
        case .schedulesDue: .accentColor
        }
    }
}

/// The one-tap fix offered next to a pace row or highlight.
private struct PaceFix {
    let isCover: Bool
    let amount: Int
    let action: () -> Void
}

/// Opens a pace row's category, or the move-money sheet that fixes it.
struct InsightsPaceFixes {
    let budgetMonth: BudgetMonth?
    let openDetails: (CategoryBudget) -> Void
    let openTransfer: (BudgetTransferContext) -> Void

    func category(_ id: String) -> CategoryBudget? {
        budgetMonth?.categoryBudgets.first { $0.categoryId == id }
    }

    /// Cover for an overspent category, or a top-up for one on pace to run
    /// out; nil when it's fine. Both open the move-money sheet, so nothing
    /// changes until it's confirmed there.
    fileprivate func fix(for categoryId: String, in overview: InsightsOverview) -> PaceFix? {
        guard let budgetMonth, let category = category(categoryId),
              let line = overview.pace.first(where: { $0.categoryId == categoryId }) else { return nil }
        if category.available < 0 {
            return PaceFix(isCover: true, amount: -category.available) {
                openTransfer(BudgetTransferContext(category: category, budget: budgetMonth))
            }
        }
        let topUp = line.topUp(dayOfMonth: overview.dayOfMonth, daysInMonth: overview.daysInMonth)
        guard topUp > 0 else { return nil }
        return PaceFix(isCover: false, amount: topUp) {
            openTransfer(BudgetTransferContext(category: category, budget: budgetMonth, topUp: topUp))
        }
    }
}

/// "Cover" or "Top up $12" as a small glass capsule.
private struct PaceFixButton: View {
    @EnvironmentObject private var store: BudgetStore
    @Environment(\.locale) private var locale
    let fix: PaceFix

    var body: some View {
        Button(action: fix.action) {
            Group {
                if fix.isCover {
                    Text("Cover")
                } else {
                    Text("Top up \(store.displayBalance(fix.amount, locale: locale))")
                }
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(fix.isCover ? Color.red : Color.accentColor)
            .lineLimit(1)
            .padding(.horizontal, 12)
            .frame(minHeight: 32)
            .glassOnIOS26(in: Capsule()) { $0.background(Color(.tertiarySystemFill), in: Capsule()) }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(fix.isCover ? "insights.cover" : "insights.topUp")
    }
}

private struct PaceRow: View {
    @EnvironmentObject private var store: BudgetStore
    @Environment(\.locale) private var locale
    @ObservedObject private var icons = AccountIconCustomizationStore.shared
    let line: InsightsPaceLine
    let monthShare: Double
    var fix: PaceFix?
    var open: () -> Void = {}

    private var color: Color {
        if line.isOver {
            return .red
        }
        if !line.isEveryday {
            return .accentColor
        }
        return line.ratio > monthShare ? .orange : .green
    }

    var body: some View {
        // The row opens Category Details, as on the Budget tab; a long press
        // also offers the fix.
        Button(action: open) { row }
            .buttonStyle(.plain)
            .accessibilityIdentifier("insights.pace.\(line.categoryId)")
            .contextMenu {
                Button("Category Details", systemImage: "info.circle", action: open)
                if let fix {
                    Button(action: fix.action) {
                        if fix.isCover {
                            Label("Cover Overspending", systemImage: "arrow.left.arrow.right")
                        } else {
                            Label("Top up \(store.displayBalance(fix.amount, locale: locale))", systemImage: "plus.circle")
                        }
                    }
                }
            }
    }

    private var row: some View {
        HStack(spacing: 12) {
            if let icon = icons.categoryIcons(for: store.currentBudgetId)[line.categoryId] {
                CustomIcon(name: icon, size: 17)
                    .frame(width: 36, height: 36)
                    .background(Color(.tertiarySystemFill), in: Circle())
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline) {
                    Text(verbatim: line.name).lineLimit(1)
                    Spacer()
                    InsightsMoney(cents: line.spent).fontWeight(.semibold)
                    Text("of \(store.displayBalance(line.budgeted))")
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                .font(.subheadline)
                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color(.tertiarySystemFill))
                        Capsule().fill(color).frame(width: proxy.size.width * min(line.ratio, 1))
                        Rectangle()
                            .fill(.primary)
                            .frame(width: 2, height: 14)
                            .offset(x: proxy.size.width * monthShare - 1)
                    }
                }
                .frame(height: 8)
                .accessibilityHidden(true)
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Spending

private struct InsightsSpendingPage: View {
    let spending: InsightsSpending
    @Binding var groupBy: InsightsGroupBy
    let open: (InsightsDrill) -> Void

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(InsightsGroupBy.allCases) { item in
                    Button {
                        groupBy = item
                    } label: {
                        Text(InsightsView.title(of: item)).filterChip(isSelected: groupBy == item)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("insights.groupBy.\(item.rawValue)")
                    .accessibilityAddTraits(groupBy == item ? .isSelected : [])
                }
            }
        }
        // The page already has the side margin.
        .contentMargins(.horizontal, 0, for: .scrollContent)
        .scrollIndicators(.hidden)
        .scrollClipDisabled()

        InsightsSpendingCards(spending: spending, open: open)
    }
}

/// The donut with its list, and what changed most.
struct InsightsSpendingCards: View {
    @EnvironmentObject private var store: BudgetStore
    @Environment(\.locale) private var locale
    let spending: InsightsSpending
    let open: (InsightsDrill) -> Void
    @State private var selectedSlice: String?
    @State private var showsList = false

    /// The donut's own slices; the rest share one gray slice.
    private static let shown = 8

    private var charted: ArraySlice<InsightsSlice> {
        spending.slices.prefix(Self.shown)
    }

    private func color(_ index: Int) -> Color {
        index < Self.shown ? insightsPalette[index] : Color(.systemGray3)
    }

    var body: some View {
        if spending.slices.isEmpty {
            ContentUnavailableView("No spending in this period", systemImage: "chart.pie")
        } else {
            VStack(spacing: 16) {
                let picked = charted.first { $0.id == selectedSlice }
                let rest = spending.total - charted.reduce(0) { $0 + $1.amount }
                Chart {
                    ForEach(Array(charted.enumerated()), id: \.element.id) { index, slice in
                        // The picked slice stands out to the full radius; the rest
                        // step back and fade.
                        SectorMark(angle: .value("Amount", Double(slice.amount)), innerRadius: .ratio(0.62),
                                   outerRadius: .ratio(picked == nil || picked?.id == slice.id ? 1 : 0.92), angularInset: 1.5)
                            .cornerRadius(4)
                            .foregroundStyle(color(index))
                            .opacity(picked == nil || picked?.id == slice.id ? 1 : 0.35)
                            .accessibilityLabel(Text(verbatim: name(slice.id, slice.name)))
                            .accessibilityValue(Text(verbatim: "\(store.displayBalance(slice.amount, locale: locale)), \(slice.share.formatted(.percent.precision(.fractionLength(0))))"))
                    }
                    if rest > 0 {
                        SectorMark(angle: .value("Amount", Double(rest)), innerRadius: .ratio(0.62),
                                   outerRadius: .ratio(picked == nil ? 1 : 0.92), angularInset: 1.5)
                            .cornerRadius(4)
                            .foregroundStyle(color(Self.shown))
                            .opacity(picked == nil ? 1 : 0.35)
                            .accessibilityLabel(Text("Other"))
                            .accessibilityValue(Text(verbatim: store.displayBalance(rest, locale: locale)))
                    }
                }
                .chartBackground { _ in
                    GeometryReader { geometry in
                        // Sized to the hole, so a long amount shrinks rather
                        // than running over the ring.
                        let hole = min(geometry.size.width, geometry.size.height) * 0.62 * 0.8
                        VStack(spacing: 2) {
                            if let picked {
                                Text(verbatim: name(picked.id, picked.name))
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                InsightsMoney(cents: picked.amount).font(.title3.bold())
                                Text(picked.share.formatted(.percent.precision(.fractionLength(0))))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            } else {
                                Text("Spent").font(.caption).foregroundStyle(.secondary)
                                InsightsMoney(cents: spending.total).font(.title3.bold())
                            }
                        }
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                        .multilineTextAlignment(.center)
                        .frame(width: hole, height: hole)
                        .position(x: geometry.size.width / 2, y: geometry.size.height / 2)
                        .animation(.snappy, value: picked?.id)
                    }
                }
                .animation(.snappy, value: selectedSlice)
                .sensoryFeedback(.selection, trigger: selectedSlice)
                // A plain tap, worked out from where it lands on the ring:
                // the chart's own selection waits for a press in a scroll view.
                .chartOverlay { _ in
                    GeometryReader { geometry in
                        Color.clear
                            .contentShape(Rectangle())
                            .onTapGesture { location in
                                tap(at: location, in: geometry.size, picked: picked)
                            }
                    }
                }
                .frame(height: 290)
                // The pie leads; the list is there for the small slices.
                Button {
                    showsList.toggle()
                } label: {
                    HStack {
                        Text(showsList ? "Hide" : "Show All")
                        Spacer()
                        Image(systemName: "chevron.down")
                            .rotationEffect(.degrees(showsList ? 180 : 0))
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.accentColor)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("insights.sliceList")
                if showsList {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(spending.slices.enumerated()), id: \.element.id) { index, slice in
                            Button {
                                open(InsightsDrill(title: name(slice.id, slice.name), ids: slice.transactionIds))
                            } label: {
                                sliceRow(slice, color: color(index))
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("insights.slice.\(slice.id)")
                            if index < spending.slices.count - 1 {
                                Divider()
                            }
                        }
                    }
                    .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
            .animation(.snappy, value: showsList)
            .insightsCard()
        }

        if !spending.changes.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                SectionTitle(title: "Biggest changes", caption: "Against the period before")
                ForEach(spending.changes.prefix(5)) { change in
                    HStack {
                        Text(verbatim: name(change.id, change.name)).lineLimit(1)
                        Spacer()
                        Change(cents: change.delta, upIsGood: false)
                    }
                    .font(.subheadline)
                    .accessibilityElement(children: .combine)
                }
            }
            .insightsCard()
        }
    }

    /// A slice shows its amount; tapping it again, or the middle, opens its
    /// transactions. Anywhere else clears it.
    private func tap(at location: CGPoint, in size: CGSize, picked: InsightsSlice?) {
        let dx = location.x - size.width / 2
        let dy = location.y - size.height / 2
        let radius = min(size.width, size.height) / 2
        let distance = (dx * dx + dy * dy).squareRoot()
        let hit = distance <= radius && distance >= radius * 0.5 ? slice(at: location, in: size) : nil
        if let picked, distance < radius * 0.5 || hit?.id == picked.id {
            open(InsightsDrill(title: name(picked.id, picked.name), ids: picked.transactionIds))
        } else {
            selectedSlice = hit?.id
        }
    }

    /// The slice under a point on the ring, which starts at the top and runs
    /// clockwise.
    private func slice(at location: CGPoint, in size: CGSize) -> InsightsSlice? {
        let dx = location.x - size.width / 2
        let dy = location.y - size.height / 2
        var turn = atan2(dx, -dy) / (2 * .pi)
        if turn < 0 {
            turn += 1
        }
        return slice(at: turn * Double(spending.total))
    }

    /// The slice holding `value`, from its running total round the donut.
    private func slice(at value: Double) -> InsightsSlice? {
        var end = 0.0
        for slice in charted {
            end += Double(slice.amount)
            if value <= end {
                return slice
            }
        }
        return nil
    }

    private func sliceRow(_ slice: InsightsSlice, color: Color) -> some View {
        HStack(spacing: 12) {
            Circle().fill(color).frame(width: 10, height: 10).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: name(slice.id, slice.name)).lineLimit(1)
                Text(slice.share.formatted(.percent.precision(.fractionLength(0))))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            InsightsMoney(cents: slice.amount)
            Image(systemName: "chevron.right")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)
        }
        .padding(.vertical, 10)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private func name(_ id: String, _ name: String) -> String {
        bucketName(id, name, locale: locale)
    }
}

// MARK: - Trends

private struct InsightsTrendsPage: View {
    @Environment(\.locale) private var locale
    let trend: InsightsTrend
    let choices: [InsightsSlice]
    @Binding var category: String?
    let heatmap: [InsightsDay]
    let payees: [InsightsSlice]
    let today: DayDate

    private var categoryName: String {
        guard let category else { return String(localized: "All spending", locale: locale) }
        return bucketName(category, choices.first { $0.id == category }?.name ?? "", locale: locale)
    }

    var body: some View {
        InsightsTrendCard(trend: trend) {
            Menu {
                Picker("Category", selection: $category) {
                    Text("All spending").tag(String?.none)
                    ForEach(choices) { choice in
                        Text(verbatim: bucketName(choice.id, choice.name, locale: locale))
                            .tag(Optional(choice.id))
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    Text(verbatim: categoryName).font(.headline).foregroundStyle(.primary).lineLimit(1)
                    Image(systemName: "chevron.up.chevron.down").imageScale(.small).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 14)
                .frame(minHeight: 44)
                .glassOnIOS26(in: Capsule()) { $0.background(Color(.tertiarySystemFill), in: Capsule()) }
            }
            .accessibilityIdentifier("insights.trendCategory")
        }
        InsightsCalendarCard(heatmap: heatmap, today: today)
        if !payees.isEmpty {
            InsightsPayeesCard(payees: payees)
        }
    }
}

struct InsightsTrendCard<Header: View>: View {
    @EnvironmentObject private var store: BudgetStore
    @Environment(\.locale) private var locale
    let trend: InsightsTrend
    /// Names the category, or picks it.
    @ViewBuilder let header: Header
    @State private var selected: Date?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            let picked = monthIndex(selected, in: trend.months.map(\.month))
            HStack(alignment: .firstTextBaseline) {
                Text("Usually").foregroundStyle(.secondary)
                InsightsMoney(cents: trend.average).font(.title2.bold())
                Text("a month").foregroundStyle(.secondary)
            }
            Chart {
                ForEach(Array(trend.months.enumerated()), id: \.offset) { index, month in
                    BarMark(x: .value("Month", month.month.utcDate, unit: .month),
                            y: .value("Amount", Double(month.amount) / 100))
                        .foregroundStyle(index == trend.months.count - 1 ? Color.accentColor.opacity(0.45) : Color.accentColor)
                        .cornerRadius(4)
                        .opacity(picked == nil || picked == index ? 1 : 0.35)
                        .annotation(position: .top, spacing: 4) {
                            if picked == index {
                                // Formatted here: chart annotations don't get the
                                // store, so `InsightsMoney` can't be used inside them.
                                VStack(spacing: 0) {
                                    Text(verbatim: month.month.utcDate.formatted(
                                        Date.FormatStyle(locale: locale, timeZone: .gmt).month(.abbreviated)
                                    ))
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    Text(verbatim: store.displayBalance(month.amount, locale: locale))
                                        .font(.caption.bold())
                                        .monospacedDigit()
                                }
                                .fixedSize()
                                .transition(.scale(scale: 0.6).combined(with: .opacity))
                            }
                        }
                }
                RuleMark(y: .value("Amount", Double(trend.average) / 100))
                    .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [4, 4]))
                    .foregroundStyle(.secondary)
            }
            .chartXAxis {
                // Every month gets its letter; the picked one shows its name.
                AxisMarks(values: .stride(by: .month)) {
                    AxisValueLabel(format: .dateTime.month(.narrow), centered: true)
                }
            }
            .chartYAxis(store.hideBalances ? .hidden : .automatic)
            .modifier(MonthTap(selected: $selected))
            .frame(height: 200)
            .accessibilityHidden(true)
            Text("The faded bar is this month so far. The dashed line is your 12-month average.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .insightsCard()
    }
}

struct InsightsPayeesCard: View {
    @Environment(\.locale) private var locale
    let payees: [InsightsSlice]

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            SectionTitle(title: "Top payees")
            ForEach(payees) { payee in
                NavigationLink {
                    InsightsTransactionsList(title: bucketName(payee.id, payee.name, locale: locale), ids: payee.transactionIds)
                } label: {
                    HStack {
                        Text(verbatim: bucketName(payee.id, payee.name, locale: locale))
                            .lineLimit(1)
                        Spacer()
                        Text("\(payee.transactionIds.count) times")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        InsightsMoney(cents: payee.amount)
                    }
                    .padding(.vertical, 8)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("insights.payee.\(payee.id)")
            }
        }
        .insightsCard()
    }
}

struct InsightsCalendarCard: View {
    @EnvironmentObject private var store: BudgetStore
    @Environment(\.calendar) private var calendar
    let heatmap: [InsightsDay]
    let today: DayDate
    @State private var selectedDay: DayDate?

    var body: some View {
        let picked = heatmap.first { $0.date == selectedDay }
        let top = max(heatmap.map(\.amount).max() ?? 0, 1)
        let lead = ((heatmap.first?.date ?? today).weekday - calendar.firstWeekday + 7) % 7
        let symbols = calendar.veryShortStandaloneWeekdaySymbols
        let ordered = Array(symbols[(calendar.firstWeekday - 1)...] + symbols[..<(calendar.firstWeekday - 1)])
        let columns = Array(repeating: GridItem(.flexible(), spacing: 6), count: 7)
        return VStack(alignment: .leading, spacing: 12) {
            SectionTitle(title: "Spending calendar", caption: "Darker days cost more. Tap a day for its transactions.")
            LazyVGrid(columns: columns, spacing: 6) {
                ForEach(Array(ordered.enumerated()), id: \.offset) { _, symbol in
                    Text(verbatim: symbol).font(.caption2).foregroundStyle(.secondary)
                }
                ForEach(0..<lead, id: \.self) { _ in Color.clear.frame(height: 1) }
                ForEach(heatmap) { day in
                    cell(day, intensity: Double(day.amount) / Double(top))
                }
            }
            if let picked {
                NavigationLink {
                    InsightsTransactionsList(title: picked.date.displayText, ids: picked.transactionIds)
                } label: {
                    HStack(spacing: 12) {
                        Text(verbatim: picked.date.displayText).font(.subheadline.weight(.semibold))
                        Spacer()
                        VStack(alignment: .trailing, spacing: 2) {
                            HStack(spacing: 4) {
                                Text("Income").foregroundStyle(.secondary)
                                InsightsMoney(cents: picked.income).foregroundStyle(picked.income > 0 ? Color.green : Color.primary)
                            }
                            HStack(spacing: 4) {
                                Text("Spent").foregroundStyle(.secondary)
                                InsightsMoney(cents: picked.amount)
                            }
                        }
                        .font(.subheadline)
                        Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                    }
                    .padding(12)
                    .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(picked.transactionIds.isEmpty)
                .accessibilityIdentifier("insights.calendarDay")
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .animation(.snappy, value: selectedDay)
        .sensoryFeedback(.selection, trigger: selectedDay)
        .insightsCard()
    }

    @ViewBuilder
    private func cell(_ day: InsightsDay, intensity: Double) -> some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        // The square leads and the number sits on it: sized the other way
        // round, the cell shrinks to its text and cuts the number off.
        let label = Color.clear
            .aspectRatio(1, contentMode: .fit)
            .overlay { Text(verbatim: "\(day.date.day)").font(.caption2.weight(.medium)) }
        if day.date > today {
            label.foregroundStyle(.tertiary)
                .overlay(shape.strokeBorder(Color(.separator), style: StrokeStyle(lineWidth: 1, dash: [3, 3])))
                .accessibilityHidden(true)
        } else {
            Button {
                selectedDay = selectedDay == day.date ? nil : day.date
            } label: {
                label
                    .foregroundStyle(intensity > 0.5 ? CatppuccinAccent.onPersistedAccent : Color.primary)
                    .background(day.amount > 0 ? Color.accentColor.opacity(0.15 + 0.85 * intensity) : Color(.tertiarySystemFill),
                                in: shape)
                    .overlay {
                        if selectedDay == day.date {
                            shape.strokeBorder(Color.accentColor, lineWidth: 2.5)
                        } else if day.date == today {
                            shape.strokeBorder(.primary, lineWidth: 2)
                        }
                    }
                    .scaleEffect(selectedDay == day.date ? 1.12 : 1)
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(selectedDay == day.date ? .isSelected : [])
            .accessibilityLabel(Text(verbatim: "\(day.date.displayText), \(store.displayBalance(day.amount))"))
        }
    }
}

// MARK: - Net worth

struct InsightsNetWorthPage: View {
    @EnvironmentObject private var store: BudgetStore
    @Environment(\.locale) private var locale
    let netWorth: InsightsNetWorth
    /// A saved report shows it on its own.
    var forecast: InsightsForecast?
    @State private var selected: Date?
    @State private var expanded: String?

    var body: some View {
        let picked = monthIndex(selected, in: netWorth.months.map(\.month))
        VStack(alignment: .leading, spacing: 10) {
            Text("Net Worth")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
                .textCase(.uppercase)
            InsightsMoney(cents: netWorth.total)
                .font(.system(size: 40, weight: .bold))
                .minimumScaleFactor(0.6)
                .lineLimit(1)
            if netWorth.quarterChange != 0 {
                HStack(spacing: 4) {
                    Change(cents: netWorth.quarterChange)
                    Text("in 3 months").foregroundStyle(.secondary)
                }
                .font(.subheadline)
            }
            Chart(netWorth.months) { month in
                AreaMark(x: .value("Month", month.month.utcDate, unit: .month), y: .value("Net Worth", Double(month.amount) / 100))
                    .foregroundStyle(Color.accentColor.opacity(0.18))
                LineMark(x: .value("Month", month.month.utcDate, unit: .month), y: .value("Net Worth", Double(month.amount) / 100))
                    .foregroundStyle(Color.accentColor)
                    .lineStyle(StrokeStyle(lineWidth: 2.5, lineCap: .round))
                if let picked, netWorth.months[picked].id == month.id {
                    RuleMark(x: .value("Month", month.month.utcDate, unit: .month))
                        .foregroundStyle(.secondary)
                    PointMark(x: .value("Month", month.month.utcDate, unit: .month), y: .value("Net Worth", Double(month.amount) / 100))
                        .foregroundStyle(Color.accentColor)
                        .symbolSize(80)
                }
            }
            .modifier(MonthTap(selected: $selected))
            .chartXAxis {
                AxisMarks(values: .stride(by: .month, count: 3)) {
                    AxisValueLabel(format: .dateTime.month(.abbreviated))
                }
            }
            .chartYAxis(.hidden)
            .frame(height: 150)
            .accessibilityHidden(true)
            if let picked {
                HStack(spacing: 4) {
                    MonthTitle(month: netWorth.months[picked].month)
                    Spacer()
                    InsightsMoney(cents: netWorth.months[picked].amount).fontWeight(.semibold)
                }
                .font(.subheadline)
            }
            HStack {
                VStack(alignment: .leading) {
                    Text("Assets").font(.caption).foregroundStyle(.secondary)
                    InsightsMoney(cents: netWorth.assets).font(.headline)
                }
                Spacer()
                VStack(alignment: .trailing) {
                    Text("Debts").font(.caption).foregroundStyle(.secondary)
                    InsightsMoney(cents: netWorth.debts).font(.headline)
                }
            }
        }
        .insightsHero()
        .accessibilityIdentifier("insights.netWorth")

        if let forecast {
            InsightsForecastCard(forecast: forecast, caption: "Budget accounts after the scheduled payments still to come")
        }

        accountsCard
    }

    /// The accounts folded into the groups the Accounts tab uses (or on and
    /// off budget, without groups), each with its total and share; a group
    /// opens to its accounts. A flat list ran long for anyone with many.
    private var accountsCard: some View {
        let buckets = InsightsAccountGroup.grouping(
            netWorth.accounts, accounts: store.accounts, groups: store.accountGroups,
            names: (other: String(localized: "Other", locale: locale), onBudget: String(localized: "On Budget", locale: locale),
                    offBudget: String(localized: "Off Budget", locale: locale))
        )
        let assets = max(buckets.map { max($0.total, 0) }.reduce(0, +), 1)
        return VStack(alignment: .leading, spacing: 12) {
            SectionTitle(title: "Accounts")
            // What the assets are made of, one segment per group.
            GeometryReader { proxy in
                HStack(spacing: 2) {
                    ForEach(Array(buckets.enumerated()), id: \.element.id) { index, bucket in
                        if bucket.total > 0 {
                            insightsPalette[index % insightsPalette.count]
                                .frame(width: max(proxy.size.width * Double(bucket.total) / Double(assets) - 2, 2))
                        }
                    }
                }
                .clipShape(Capsule())
            }
            .frame(height: 10)
            .accessibilityHidden(true)
            VStack(spacing: 0) {
                ForEach(Array(buckets.enumerated()), id: \.element.id) { index, bucket in
                    Button {
                        expanded = expanded == bucket.id ? nil : bucket.id
                    } label: {
                        HStack(spacing: 10) {
                            Circle()
                                .fill(bucket.total > 0 ? insightsPalette[index % insightsPalette.count] : Color.red)
                                .frame(width: 10, height: 10)
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(verbatim: bucket.name).lineLimit(1)
                                if bucket.total > 0 {
                                    Text((Double(bucket.total) / Double(assets)).formatted(.percent.precision(.fractionLength(0))))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            InsightsMoney(cents: bucket.total)
                                .fontWeight(.semibold)
                                .foregroundStyle(bucket.total < 0 ? .red : .primary)
                            Image(systemName: "chevron.down")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.tertiary)
                                .rotationEffect(.degrees(expanded == bucket.id ? 180 : 0))
                                .accessibilityHidden(true)
                        }
                        .padding(.vertical, 10)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("insights.accountGroup.\(bucket.id)")
                    if expanded == bucket.id {
                        VStack(spacing: 0) {
                            ForEach(bucket.accounts) { account in
                                HStack {
                                    Text(verbatim: account.name).lineLimit(1)
                                    Spacer()
                                    InsightsMoney(cents: account.balance).foregroundStyle(account.balance < 0 ? .red : .secondary)
                                }
                                .font(.subheadline)
                                .padding(.vertical, 6)
                                .padding(.leading, 20)
                                .accessibilityElement(children: .combine)
                            }
                        }
                        .transition(.opacity.combined(with: .move(edge: .top)))
                    }
                    if index < buckets.count - 1 {
                        Divider()
                    }
                }
            }
        }
        .animation(.snappy, value: expanded)
        .insightsCard()
    }
}

struct InsightsForecastCard: View {
    let forecast: InsightsForecast
    let caption: LocalizedStringKey

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionTitle(title: "End of the month", caption: caption)
            InsightsMoney(cents: forecast.end).font(.title2.bold())
            HStack(spacing: 4) {
                Text("Lowest point")
                InsightsMoney(cents: forecast.low)
            }
            .font(.subheadline)
            .foregroundStyle(forecast.low < 0 ? .red : .secondary)
        }
        .insightsCard()
        .accessibilityElement(children: .combine)
    }
}
