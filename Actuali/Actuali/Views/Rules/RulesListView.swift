import SwiftUI

enum RuleRowLocalization {
    nonisolated static func fragment(
        _ value: String.LocalizationValue,
        locale: Locale,
        bundle: Bundle = .main
    ) -> String {
        String(localized: LocalizedStringResource(value, locale: locale, bundle: bundle))
    }

    nonisolated static func joiner(
        isAnd: Bool,
        locale: Locale,
        bundle: Bundle = .main
    ) -> String {
        fragment(isAnd ? "and" : "or", locale: locale, bundle: bundle)
    }
}

/// Manage the rules Actual applies to incoming transactions (GH #222).
/// Mirrors the web's mobile rules page: stage badge, an IF/THEN summary per
/// rule, search over that summary text, and swipe to delete.
struct RulesListView: View {
    @EnvironmentObject var budgetStore: BudgetStore
    @Environment(\.locale) private var locale
    @State private var searchText = ""
    @State private var editingRule: Rule?
    @State private var suggestions: [RuleSuggestion] = []
    @State private var selectedSuggestion: RuleSuggestion?
    @State private var isCreating = false
    @State private var failureMessage: String?
    @State private var hasLoaded = false
    private var summary: RuleSummary {
        budgetStore.ruleSummary
    }

    private var filteredRules: [Rule] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased(with: locale)
        guard !query.isEmpty else { return budgetStore.rules }
        return budgetStore.rules.filter {
            summary.searchText($0, locale: locale).contains(query)
        }
    }

    var body: some View {
        Group {
            if !hasLoaded {
                ProgressView()
            } else if !budgetStore.rulesSupported {
                ContentUnavailableView(
                    String(localized: "Rules Unavailable"),
                    systemImage: "slider.horizontal.3",
                    description: Text(String(localized: "This budget file has no rules table. Open it in Actual once to add one."))
                )
            } else if budgetStore.rules.isEmpty, suggestions.isEmpty {
                ContentUnavailableView {
                    Label(String(localized: "No Rules"), systemImage: "slider.horizontal.3")
                } description: {
                    Text(String(localized: "Rules rewrite transactions as they're added — renaming payees, setting categories, and more."))
                } actions: {
                    Button(String(localized: "Create Rule")) { isCreating = true }
                }
            } else {
                rulesList
            }
        }
        .navigationTitle("Rules")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if budgetStore.rulesSupported {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        isCreating = true
                    } label: {
                        Label("Add Rule", systemImage: "plus")
                    }
                }
            }
        }
        .sheet(item: $editingRule) { rule in
            NavigationStack { RuleEditorView(rule: rule) }
        }
        .sheet(item: $selectedSuggestion) { suggestion in
            NavigationStack { RuleEditorView(rule: suggestion.draft(), isSuggestion: true, rulePair: suggestion.pair) }
        }
        .sheet(isPresented: $isCreating) {
            NavigationStack { RuleEditorView(rule: .empty()) }
        }
        .alert("Couldn't Delete Rule", isPresented: Binding(
            get: { failureMessage != nil },
            set: {
                if !$0 {
                    failureMessage = nil
                }
            }
        )) {
            Button("OK") { failureMessage = nil }
        } message: {
            Text(failureMessage ?? "")
        }
        .task(id: budgetStore.currentBudgetId) {
            hasLoaded = false
            await budgetStore.loadRules()
            suggestions = await budgetStore.ruleSuggestions()
            hasLoaded = true
        }
        .onChange(of: budgetStore.rules) {
            guard hasLoaded else { return }
            Task { suggestions = await budgetStore.ruleSuggestions() }
        }
        .refreshable {
            await budgetStore.loadRules()
            suggestions = await budgetStore.ruleSuggestions()
        }
    }

    private var rulesList: some View {
        List {
            if searchText.isEmpty, !suggestions.isEmpty {
                Section("Suggested rules from recent category changes") {
                    ForEach(suggestions) { suggestion in
                        Button {
                            selectedSuggestion = suggestion
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                RuleRow(rule: suggestion.draft(), summary: summary, isOwnedBySchedule: false)
                                ForEach(suggestion.examples) { row in
                                    HStack {
                                        Text(Transaction.formattedDate(from: row.date))
                                        Spacer()
                                        Text(budgetStore.formatCurrency(row.amount, locale: locale))
                                    }
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("ruleSuggestion.\(suggestion.id)")
                        .swipeActions(allowsFullSwipe: false) {
                            Button("Dismiss") {
                                guard let budgetId = budgetStore.currentBudgetId else { return }
                                SmartInboxItem.dismiss(suggestion.dismissalId, in: budgetId)
                                suggestions.removeAll { $0.id == suggestion.id }
                            }
                            .accessibilityIdentifier("ruleSuggestion.dismiss")
                        }
                    }
                }
            }
            if filteredRules.isEmpty, !searchText.isEmpty {
                // Searching past every rule shouldn't leave a blank screen.
                ContentUnavailableView.search(text: searchText)
                    .listRowBackground(Color.clear)
            } else if !filteredRules.isEmpty {
                Section {
                    ForEach(filteredRules) { rule in
                        Button {
                            editingRule = rule
                        } label: {
                            RuleRow(
                                rule: rule,
                                summary: summary,
                                isOwnedBySchedule: budgetStore.scheduleOwnedRuleIds.contains(rule.id)
                            )
                        }
                        // Without an explicit shape, a plain-styled button only
                        // takes taps on the text itself, not the empty width
                        // beside it.
                        .buttonStyle(.plain)
                        .contentShape(Rectangle())
                        .swipeActions(edge: .trailing) {
                            // A schedule's rule can't be deleted — the schedule
                            // owns it, same as upstream's `deleteRule`.
                            if !budgetStore.scheduleOwnedRuleIds.contains(rule.id) {
                                Button("Delete", role: .destructive) { delete(rule) }
                            }
                        }
                    }
                } footer: {
                    Text("Rules run in stage order: Pre, then Default, then Post. Within a stage, the most specific rule runs last.")
                }
            }
        }
        .searchable(
            text: $searchText,
            placement: .navigationBarDrawer(displayMode: .always),
            prompt: String(localized: "Search rules")
        )
    }

    private func delete(_ rule: Rule) {
        Task {
            do {
                try await budgetStore.deleteRule(rule)
            } catch {
                failureMessage = error.localizedDescription
            }
        }
    }
}

/// One rule: stage badge, the conditions under IF, the actions under THEN.
struct RuleRow: View {
    let rule: Rule
    let summary: RuleSummary
    let isOwnedBySchedule: Bool
    @Environment(\.locale) private var locale

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(rule.stage.label(locale: locale).uppercased(with: locale))
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(stageColor.opacity(0.18), in: RoundedRectangle(cornerRadius: 4))
                    .foregroundStyle(stageColor)

                if isOwnedBySchedule {
                    Label("Schedule", systemImage: "calendar")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            labelled(RuleRowLocalization.fragment("IF", locale: locale),
                     lines: rule.conditions.map { summary.condition($0, locale: locale) },
                     joiner: RuleRowLocalization.joiner(isAnd: rule.conditionsOp == .and, locale: locale))
            labelled(RuleRowLocalization.fragment("THEN", locale: locale),
                     lines: rule.actions.map { summary.action($0, locale: locale) },
                     joiner: nil)
        }
        .padding(.vertical, 2)
    }

    private var stageColor: Color {
        switch rule.stage {
        case .pre: .blue
        case .default: .secondary
        case .post: .orange
        }
    }

    /// `joiner` prefixes every line but the first ("and"/"or"), the way
    /// `RuleRow.tsx` renders `prefix={i > 0 ? conditionsOp : null}`.
    private func labelled(_ title: String, lines: [String], joiner: String?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                Text(index > 0 ? "\(joiner.map { $0 + " " } ?? "")\(line)" : line)
                    .font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

#Preview {
    NavigationStack {
        RulesListView()
            .environmentObject(BudgetStore.previewInstance())
    }
}
