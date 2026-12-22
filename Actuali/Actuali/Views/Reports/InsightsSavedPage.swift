import SwiftUI

/// The reports the user set up, which sync with the budget (`SavedReports`).
struct InsightsSavedPage: View {
    @EnvironmentObject private var store: BudgetStore
    @Environment(\.locale) private var locale
    let saved: SavedReportList
    let results: [String: SavedReportResult]
    let today: DayDate
    let fixes: InsightsPaceFixes
    let open: (InsightsDrill) -> Void
    let edit: (SavedReport) -> Void
    let move: (SavedReport, _ up: Bool) -> Void
    let delete: (SavedReport) -> Void

    var body: some View {
        if saved.reports.isEmpty {
            ContentUnavailableView(
                "No Saved Reports", systemImage: "bookmark",
                description: Text("Save reports with their own period, accounts and categories. They sync with your budget.")
            )
        }
        ForEach(saved.reports) { report in
            header(report)
            card(report)
        }
        Button {
            edit(SavedReport(id: UUID().uuidString.lowercased(), type: .spending, comparePrevious: true))
        } label: {
            Label("Add Report", systemImage: "plus")
                .font(.headline)
                .frame(maxWidth: .infinity, minHeight: 32)
        }
        .glassButtonStyle()
        .accessibilityIdentifier("insights.saved.add")
    }

    private func header(_ report: SavedReport) -> some View {
        let labels = SavedReportLabels(store: store, locale: locale)
        let title = labels.title(of: report)
        return HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: title).font(.title3.bold()).lineLimit(2)
                if let summary = labels.summary(of: report) {
                    Text(verbatim: summary).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            Spacer()
            Menu {
                if report.type != nil {
                    Button("Edit", systemImage: "pencil") { edit(report) }
                }
                if saved.canReorder, report.id != saved.reports.first?.id {
                    Button("Move Up", systemImage: "arrow.up") { move(report, true) }
                }
                if saved.canReorder, report.id != saved.reports.last?.id {
                    Button("Move Down", systemImage: "arrow.down") { move(report, false) }
                }
                Button("Delete", systemImage: "trash", role: .destructive) { delete(report) }
            } label: {
                Image(systemName: "ellipsis")
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .foregroundStyle(.primary)
            .accessibilityLabel(Text("Options for \(title)"))
            .accessibilityIdentifier("insights.saved.menu.\(report.id)")
        }
        .padding(.top, 8)
    }

    @ViewBuilder
    private func card(_ report: SavedReport) -> some View {
        switch results[report.id] {
        case _ where report.type == nil:
            Text("This version of Actuali can’t show this report.")
                .foregroundStyle(.secondary)
                .insightsCard()
        case nil:
            ProgressView().frame(maxWidth: .infinity, minHeight: 120)
        case .cashFlow(let flow, let months):
            InsightsCashFlowCard(months: months, total: flow)
        case .spending(let spending):
            InsightsSpendingCards(spending: spending, open: open)
        case .trend(let trend):
            InsightsTrendCard(trend: trend) {
                Text(verbatim: SavedReportLabels(store: store, locale: locale).categories(Array(report.categoryIds.prefix(1))))
                    .font(.headline)
            }
        case .calendar(let days):
            InsightsCalendarCard(heatmap: days, today: today)
        case .payees(let payees):
            if payees.isEmpty {
                ContentUnavailableView("No spending in this period", systemImage: "person.2")
            } else {
                InsightsPayeesCard(payees: payees)
            }
        case .netWorth(let netWorth):
            InsightsNetWorthPage(netWorth: netWorth)
        case .forecast(let forecast):
            InsightsForecastCard(forecast: forecast, caption: "After the scheduled payments still to come")
        case .pace(let overview):
            if overview.pace.isEmpty {
                ContentUnavailableView("No budget set", systemImage: "chart.bar.xaxis")
            } else {
                InsightsPaceCard(overview: overview, fixes: fixes)
            }
        }
    }
}

/// A saved report's setup in words.
@MainActor
struct SavedReportLabels {
    let store: BudgetStore
    let locale: Locale

    func title(of report: SavedReport) -> String {
        report.name ?? report.type.map(title(of:)) ?? String(localized: "Report", locale: locale)
    }

    func title(of type: SavedReportType) -> String {
        switch type {
        case .cashFlow: String(localized: "Cash Flow", locale: locale)
        case .spending: String(localized: "Spending", locale: locale)
        case .categoryTrend: String(localized: "Category trend", locale: locale)
        case .spendingCalendar: String(localized: "Spending calendar", locale: locale)
        case .topPayees: String(localized: "Top payees", locale: locale)
        case .netWorth: String(localized: "Net Worth", locale: locale)
        case .balanceForecast: String(localized: "End of the month", locale: locale)
        case .budgetPace: String(localized: "Budget pace", locale: locale)
        }
    }

    /// The period, accounts and categories, as far as the type uses them.
    func summary(of report: SavedReport) -> String? {
        guard let type = report.type else { return nil }
        var parts: [String] = []
        if type.usesRange {
            parts.append(range(report.range))
        }
        if type.usesAccounts {
            parts.append(accounts(report.accountIds, for: type))
        }
        // A category trend names its category on the card.
        if type.usesCategories, type != .categoryTrend, !report.categoryIds.isEmpty {
            parts.append(categories(report.categoryIds))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    func range(_ range: SavedReportRange) -> String {
        switch range {
        case .relative(.thisMonth): String(localized: "This month", locale: locale)
        case .relative(.lastMonth): String(localized: "Last month", locale: locale)
        case .relative(.lastThreeMonths): String(localized: "Last 3 months", locale: locale)
        case .relative(.lastTwelveMonths): String(localized: "Last 12 months", locale: locale)
        case .relative(.yearToDate): String(localized: "Year to date", locale: locale)
        case .fixed(let start, let end): "\(start.displayText) – \(end.displayText)"
        }
    }

    func allAccounts(for type: SavedReportType) -> String {
        type == .netWorth ? String(localized: "All Accounts", locale: locale) : String(localized: "On Budget", locale: locale)
    }

    func accounts(_ ids: [String], for type: SavedReportType) -> String {
        ids.isEmpty ? allAccounts(for: type) : Self.short(ids.compactMap { id in store.accounts.first { $0.id == id }?.name })
    }

    func categories(_ ids: [String]) -> String {
        guard !ids.isEmpty else { return String(localized: "All spending", locale: locale) }
        let all = store.categoryGroups.flatMap(\.categories)
        return Self.short(ids.compactMap { id in all.first { $0.id == id }?.name })
    }

    /// The first two names and how many more there are; a dash when none of
    /// them exist any more.
    nonisolated static func short(_ names: [String]) -> String {
        guard !names.isEmpty else { return "—" }
        return names.prefix(2).joined(separator: ", ") + (names.count > 2 ? " +\(names.count - 2)" : "")
    }
}

/// Adds a report or edits one. A report keeps its type once it's saved.
struct SavedReportEditor: View {
    @EnvironmentObject private var store: BudgetStore
    @Environment(\.locale) private var locale
    @Environment(\.dismiss) private var dismiss
    /// Kept from when it opened: the report joins the saved ones just before it closes.
    @State private var isNew: Bool
    let save: (SavedReport) async throws -> Void
    private let original: SavedReport
    @State private var type: SavedReportType
    @State private var draft: SavedReport
    @State private var isSaving = false
    @State private var saveError: String?

    init(report: SavedReport, isNew: Bool, save: @escaping (SavedReport) async throws -> Void) {
        original = report
        _isNew = State(initialValue: isNew)
        self.save = save
        _type = State(initialValue: report.type ?? .spending)
        _draft = State(initialValue: report)
    }

    private var labels: SavedReportLabels {
        SavedReportLabels(store: store, locale: locale)
    }

    /// A range another app set as fixed dates can be kept, not made here.
    private var ranges: [SavedReportRange] {
        let relative = SavedReportPeriod.allCases.map(SavedReportRange.relative)
        return relative.contains(original.range) ? relative : [original.range] + relative
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if isNew {
                        Picker("Type", selection: $type) {
                            ForEach(SavedReportType.allCases) { Text(verbatim: labels.title(of: $0)).tag($0) }
                        }
                        .accessibilityIdentifier("savedReport.type")
                    }
                    TextField("Name (optional)", text: Binding(get: { draft.name ?? "" }, set: { draft.name = $0 }))
                        .accessibilityIdentifier("savedReport.name")
                }
                if type.usesRange {
                    Section {
                        Picker("Period", selection: $draft.range) {
                            ForEach(ranges, id: \.self) { Text(verbatim: labels.range($0)).tag($0) }
                        }
                        .accessibilityIdentifier("savedReport.period")
                        if type == .spending {
                            Picker("Group by", selection: $draft.groupBy) {
                                ForEach(InsightsGroupBy.allCases) { Text(InsightsView.title(of: $0)).tag($0) }
                            }
                            .accessibilityIdentifier("savedReport.groupBy")
                            Toggle("Compare with the last period", isOn: $draft.comparePrevious)
                                .accessibilityIdentifier("savedReport.compare")
                        }
                    }
                }
                Section {
                    if type.usesAccounts {
                        NavigationLink {
                            SavedReportPickList(
                                title: "Accounts", all: labels.allAccounts(for: type),
                                options: store.accounts.filter { !$0.closed || original.accountIds.contains($0.id) }
                                    .map { ($0.id, $0.name) },
                                selection: $draft.accountIds
                            )
                        } label: {
                            LabeledContent("Accounts", value: labels.accounts(draft.accountIds, for: type))
                        }
                        .accessibilityIdentifier("savedReport.accounts")
                    }
                    if type.usesCategories {
                        let isTrend = type == .categoryTrend
                        NavigationLink {
                            SavedReportPickList(
                                title: isTrend ? "Category" : "Categories", all: labels.categories([]),
                                options: store.categoryGroups.flatMap(\.categories)
                                    .filter { !$0.isIncome || original.categoryIds.contains($0.id) }
                                    .map { ($0.id, $0.name) },
                                single: isTrend, selection: $draft.categoryIds
                            )
                        } label: {
                            LabeledContent(isTrend ? "Category" : "Categories",
                                           value: labels.categories(isTrend ? Array(draft.categoryIds.prefix(1)) : draft.categoryIds))
                        }
                        .accessibilityIdentifier("savedReport.categories")
                    }
                }
            }
            .navigationTitle(isNew ? "Add Report" : "Edit Report")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: commit)
                        .disabled(isSaving)
                        .accessibilityIdentifier("savedReport.save")
                }
            }
            .alert("Error", isPresented: Binding(get: { saveError != nil }, set: {
                if !$0 {
                    saveError = nil
                }
            }),
            presenting: saveError) { _ in
                Button("OK", role: .cancel) {}
            } message: { Text(verbatim: $0) }
        }
    }

    private func commit() {
        var report = draft
        report.type = type
        let name = draft.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        report.name = name.isEmpty ? nil : name
        isSaving = true
        Task {
            do {
                try await save(report)
                dismiss()
            } catch {
                saveError = error.localizedDescription
                isSaving = false
            }
        }
    }
}

/// Picks some of `options`, or none, which means all of them.
private struct SavedReportPickList: View {
    @Environment(\.dismiss) private var dismiss
    let title: LocalizedStringKey
    let all: String
    let options: [(id: String, name: String)]
    var single = false
    @Binding var selection: [String]

    private var chosen: [String] {
        single ? Array(selection.prefix(1)) : selection
    }

    var body: some View {
        List {
            row(all, isSelected: selection.isEmpty) { selection = [] }
                .accessibilityIdentifier("savedReport.pick.all")
            Section {
                ForEach(options, id: \.id) { option in
                    row(option.name, isSelected: chosen.contains(option.id)) { toggle(option.id) }
                        .accessibilityIdentifier("savedReport.pick.\(option.id)")
                }
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }

    private func toggle(_ id: String) {
        if single {
            selection = [id]
        } else if selection.contains(id) {
            selection.removeAll { $0 == id }
        } else {
            selection.append(id)
        }
    }

    private func row(_ name: String, isSelected: Bool, pick: @escaping () -> Void) -> some View {
        Button {
            pick()
            if single {
                dismiss()
            }
        } label: {
            HStack {
                Text(verbatim: name)
                Spacer()
                if isSelected {
                    Image(systemName: "checkmark").foregroundStyle(.tint)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
