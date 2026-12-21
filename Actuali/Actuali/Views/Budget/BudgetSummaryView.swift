import SwiftUI

/// Actions available from the envelope budget summary result menu.
enum EnvelopeBudgetSummaryAction: Equatable {
    case resetBuffer
    case disableAutoBuffer
    case moveToCategory
    case holdForNextMonth
    case coverFromCategory
}

extension EnvelopeBudgetSummaryAction {
    nonisolated static func available(for summary: EnvelopeBudgetSummary) -> [Self] {
        var actions: [Self] = []

        if summary.toBudget > 0 {
            actions.append(.moveToCategory)
            if summary.autoBuffered == 0 {
                actions.append(.holdForNextMonth)
            }
        } else if summary.toBudget < 0 {
            actions.append(.coverFromCategory)
        }

        if summary.forNextMonth > 0 {
            actions.append(summary.manualBuffered == 0 ? .disableAutoBuffer : .resetBuffer)
        }

        return actions
    }
}

/// Interactive To Budget / Overbudgeted cell used by compact budget summaries.
struct BudgetBufferCompactSummaryStat: View {
    @EnvironmentObject private var budgetStore: BudgetStore
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.locale) private var locale
    @State private var showingSummary = false

    let stat: CompactBudgetOverview.Stat
    var alignment: HorizontalAlignment = .trailing

    private var displayedLabel: String {
        showsOverbudgeted(stat.amount, isMasked: budgetStore.hideBalances)
            ? String(localized: "Overbudgeted", locale: locale)
            : String(localized: "To Budget", locale: locale)
    }

    var body: some View {
        VStack(alignment: alignment, spacing: 2) {
            Text(displayedLabel)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                .minimumScaleFactor(dynamicTypeSize.isAccessibilitySize ? 1 : 0.65)
                .allowsTightening(!dynamicTypeSize.isAccessibilitySize)
                .fixedSize(horizontal: false, vertical: dynamicTypeSize.isAccessibilitySize)

            Button {
                showingSummary = true
            } label: {
                Text(budgetStore.displayBalance(stat.amount))
                    .font(.footnote.weight(.semibold))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(dynamicTypeSize.isAccessibilitySize ? 1 : 0.35)
                    .allowsTightening(!dynamicTypeSize.isAccessibilitySize)
                    .foregroundStyle(resultColor)
                    .animatedAmount(budgetStore.displayBalance(stat.amount))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(ReportStrings.format(
                "%@, %@",
                displayedLabel,
                budgetStore.displayBalance(stat.amount),
                locale: locale,
                bundle: .main
            ))
            .accessibilityHint(Text(String(localized: "Opens the budget summary", locale: locale)))
        }
        .fullScreenCover(isPresented: $showingSummary) {
            if let budget = budgetStore.currentBudgetMonth, budget.toBudget != nil {
                BudgetSummarySheet(month: budget.month)
            }
        }
    }

    private var resultColor: Color {
        switch CompactBalanceTone(amount: stat.amount, isMasked: budgetStore.hideBalances) {
        case .negative: .red
        case .zero: .secondary
        case .positive: .green
        case .masked: .primary
        }
    }
}

/// Budget summary presented as a centered Liquid Glass card for an envelope budget.
struct BudgetSummarySheet: View {
    @EnvironmentObject private var budgetStore: BudgetStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @State private var summary: EnvelopeBudgetSummary?
    @State private var showingActions = false
    @State private var showingCategorySheet = false
    @State private var showingHoldSheet = false
    @State private var bufferErrorMessage: String?

    let month: String

    private var resultTitle: String {
        showsOverbudgeted(summary?.toBudget ?? 0, isMasked: budgetStore.hideBalances)
            ? String(localized: "Overbudgeted", locale: locale)
            : String(localized: "To Budget", locale: locale)
    }

    private var previousMonthTitle: String {
        guard let previousMonth = BudgetStore.shiftBudgetMonth(month, by: -1),
              let monthNumber = Int(previousMonth.split(separator: "-").last ?? "0"),
              (1...12).contains(monthNumber) else {
            return String(localized: "Overspent", locale: locale)
        }
        let symbols = Self.shortMonthSymbols(locale)
        guard symbols.indices.contains(monthNumber - 1) else {
            return String(localized: "Overspent", locale: locale)
        }
        let monthName = symbols[monthNumber - 1]
        return String(format: String(localized: "Overspent in %@", locale: locale), monthName)
    }

    private nonisolated static let formatterCache = FormatterCache<DateFormatter>()

    private nonisolated static func shortMonthSymbols(_ locale: Locale) -> [String] {
        let formatter = formatterCache.value("BudgetSummary|\(locale.identifier)") {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: locale.identifier)
            return formatter
        }
        return formatter.shortMonthSymbols ?? []
    }

    var body: some View {
        ZStack {
            Color.black.opacity(0.22)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture { dismiss() }

            glassCard
                .padding(.horizontal, 24)
                .frame(maxWidth: 390)
                .contentShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
                .onTapGesture {}
        }
        .presentationBackground(.clear)
        .task(id: month) { await loadSummary() }
        .alert(
            String(localized: "Unable to update buffer"),
            isPresented: Binding(
                get: { bufferErrorMessage != nil },
                set: {
                    if !$0 {
                        bufferErrorMessage = nil
                    }
                }
            )
        ) {
            Button(String(localized: "OK"), role: .cancel) { bufferErrorMessage = nil }
        } message: {
            Text(bufferErrorMessage ?? String(localized: "The buffer could not be updated."))
        }
        .confirmationDialog(
            resultTitle,
            isPresented: $showingActions,
            titleVisibility: .visible
        ) {
            if let summary {
                ForEach(Array(EnvelopeBudgetSummaryAction.available(for: summary).enumerated()), id: \.offset) { _, action in
                    switch action {
                    case .resetBuffer:
                        Button(String(localized: "Reset next month's buffer")) {
                            resetBuffer()
                        }
                    case .disableAutoBuffer:
                        Button(String(localized: "Disable current auto hold")) {
                            disableAutoBuffer()
                        }
                    case .moveToCategory:
                        Button(String(localized: "Move to a category")) {
                            showingCategorySheet = true
                        }
                    case .holdForNextMonth:
                        Button(String(localized: "Hold for next month")) {
                            showingHoldSheet = true
                        }
                    case .coverFromCategory:
                        Button(String(localized: "Cover from a category")) {
                            showingCategorySheet = true
                        }
                    }
                }

                Button(String(localized: "Cancel"), role: .cancel) {}
            }
        }
        .sheet(
            isPresented: $showingHoldSheet,
            onDismiss: { Task { await loadSummary() } }
        ) {
            if let summary, summary.toBudget > 0 {
                BudgetBufferSheet(month: month, available: summary.toBudget)
            }
        }
        .sheet(
            isPresented: $showingCategorySheet,
            onDismiss: { Task { await loadSummary() } }
        ) {
            if let current = budgetStore.currentBudgetMonth, current.toBudget != nil {
                BudgetTransferSheet(context: BudgetTransferContext(toBudgetIn: current))
            }
        }
    }

    private var glassCard: some View {
        VStack(spacing: 0) {
            HStack {
                Text(String(localized: "Budget Summary"))
                    .font(.title3.weight(.semibold))
                Spacer()
                Button { dismiss() } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 15, weight: .semibold))
                        .frame(width: 32, height: 32)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(String(localized: "Close Budget Summary")))
            }

            Divider()
                .padding(.vertical, 14)

            if let summary {
                VStack(spacing: 0) {
                    summaryRow(String(localized: "Available Funds"), summary.availableFunds)
                    summaryRow(
                        previousMonthTitle,
                        summary.lastMonthOverspent,
                        tint: amountSignalColor(.red, when: summary.lastMonthOverspent < 0, otherwise: .primary, isMasked: budgetStore.hideBalances)
                    )
                    summaryRow(
                        String(localized: "Budgeted"),
                        -summary.budgeted,
                        tint: amountSignalColor(.secondary, when: summary.budgeted <= 0, otherwise: .primary, isMasked: budgetStore.hideBalances)
                    )
                    summaryRow(
                        String(localized: "For next month"),
                        -summary.forNextMonth,
                        tint: amountSignalColor(.secondary, when: summary.forNextMonth <= 0, otherwise: .primary, isMasked: budgetStore.hideBalances)
                    )

                    Divider()
                        .padding(.vertical, 14)

                    Button { showingActions = true } label: {
                        VStack(spacing: 4) {
                            Text(resultTitle)
                                .font(.body.weight(.semibold))
                            Text(budgetStore.displayBalance(summary.toBudget))
                                .font(.title3.weight(.semibold))
                                .monospacedDigit()
                                .lineLimit(1)
                                .underline()
                        }
                        .frame(maxWidth: .infinity, minHeight: 64)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(budgetResultColor(summary.toBudget, isMasked: budgetStore.hideBalances, accent: budgetStore.accent))
                    .accessibilityIdentifier("budgetSummaryResultAction")
                }
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity, minHeight: 180)
            }
        }
        .padding(22)
        .background {
            if #available(iOS 26.0, *) {
                Color.clear
            } else {
                RoundedRectangle(cornerRadius: 28, style: .continuous)
                    .fill(.ultraThinMaterial)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
        .modifier(BudgetSummaryGlassModifier())
    }

    private func summaryRow(
        _ title: String,
        _ amount: Int,
        tint: Color = .primary
    ) -> some View {
        HStack(spacing: 12) {
            Text(title)
            Spacer()
            Text(budgetStore.displayBalance(amount))
                .monospacedDigit()
                .foregroundStyle(tint)
        }
        .frame(maxWidth: .infinity, minHeight: 38, alignment: .leading)
    }

    private func loadSummary() async {
        summary = await budgetStore.fetchEnvelopeBudgetSummary(month)
    }

    private func resetBuffer() {
        Task {
            do {
                try await budgetStore.resetBudgetBuffer(month: month)
                await loadSummary()
            } catch {
                bufferErrorMessage = error.localizedDescription
            }
        }
    }

    private func disableAutoBuffer() {
        Task {
            do {
                try await budgetStore.disableAutomaticBudgetBuffer(month: month)
                await loadSummary()
            } catch {
                bufferErrorMessage = error.localizedDescription
            }
        }
    }
}

private struct BudgetSummaryGlassModifier: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.glassEffect(.regular, in: .rect(cornerRadius: 28))
        } else {
            content.background(
                .ultraThinMaterial,
                in: RoundedRectangle(cornerRadius: 28, style: .continuous)
            )
        }
    }
}
