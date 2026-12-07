import PhotosUI
import SwiftUI

/// The Add tab's photo importer: pick receipt photos or order screenshots,
/// have the configured AI provider read them, then review what it found
/// before anything is written to the budget.
struct ReceiptImportView: View {
    @EnvironmentObject private var budgetStore: BudgetStore
    @Environment(\.dismiss) private var dismiss

    /// The account new transactions are added to.
    let accountId: String

    private let settings = LLMSettings()
    private let usageLog = LLMUsageLog()

    private enum Phase {
        case picking
        case reading
        case review
    }

    @State private var phase = Phase.picking
    @State private var selection: [PhotosPickerItem] = []
    @State private var drafts: [ReceiptDraft] = []
    @State private var errorMessage: String?
    @State private var needsSetup = false
    @State private var isSaving = false
    @State private var detent = PresentationDetent.medium

    var body: some View {
        NavigationStack {
            content
                .navigationTitle(String(localized: "Add from Photos"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(String(localized: "Cancel")) { dismiss() }
                            .accessibilityIdentifier("receiptImport.cancel")
                    }
                    if phase == .review, !drafts.isEmpty {
                        ToolbarItem(placement: .confirmationAction) {
                            Button(String(localized: "Save")) {
                                Task { await save() }
                            }
                            .disabled(isSaving)
                            .accessibilityIdentifier("receiptImport.save")
                        }
                    }
                }
                // Also runs on the way back from the settings screen, so
                // adding a key there clears the setup prompt.
                .onAppear { needsSetup = (try? settings.makeAnalyzer()) == nil }
        }
        .presentationDetents([.medium, .large], selection: $detent)
    }

    @ViewBuilder private var content: some View {
        if needsSetup {
            ContentUnavailableView {
                Label(String(localized: "Set Up AI Assistant"), systemImage: "sparkles")
            } description: {
                Text(String(localized: "Add your own AI provider API key to read receipts and order screenshots."))
            } actions: {
                NavigationLink(String(localized: "Open AI Assistant")) {
                    AIAssistantSettingsView()
                }
                .accessibilityIdentifier("receiptImport.openSettings")
            }
        } else {
            switch phase {
            case .picking: picker
            case .reading: ProgressView(String(localized: "Reading photos…"))
            case .review: review
            }
        }
    }

    // MARK: Picking

    private var picker: some View {
        PhotosPicker(
            selection: $selection,
            maxSelectionCount: 10,
            selectionBehavior: .continuous,
            matching: .images,
            preferredItemEncoding: .compatible
        ) {
            EmptyView()
        }
        .photosPickerStyle(.inline)
        // The bar below replaces the picker's own Add and Cancel buttons.
        .photosPickerDisabledCapabilities(.selectionActions)
        .photosPickerAccessoryVisibility(.hidden, edges: .bottom)
        .ignoresSafeArea(edges: .bottom)
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 8) {
                if let errorMessage {
                    Text(errorMessage)
                        .font(.footnote)
                        .foregroundStyle(.red)
                        .multilineTextAlignment(.center)
                } else if let estimate {
                    Text(estimate)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Button {
                    Task { await read() }
                } label: {
                    Text(String(localized: "Read Photos"))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(selection.isEmpty)
                .accessibilityIdentifier("receiptImport.read")
            }
            .padding()
            .background(.bar)
        }
    }

    /// What reading the selected photos is likely to cost. Nil with nothing
    /// selected, and for a provider that reports its own cost before it has
    /// reported one: there are no token prices to estimate from.
    private var estimate: String? {
        guard !selection.isEmpty else { return nil }
        let provider = settings.provider
        if provider.reportsCost, usageLog.month().averageCostPerImage == nil {
            return nil
        }
        let cost = usageLog.estimatedCostPerImage(prices: settings.prices(for: provider)) * Double(selection.count)
        return String(localized: "Estimated cost: \(AIAssistantSettingsView.dollars(cost))")
    }

    private func read() async {
        errorMessage = nil
        phase = .reading
        do {
            let analyzer = try settings.makeAnalyzer()
            var images: [ReceiptImage] = []
            for item in selection {
                guard let data = try await item.loadTransferable(type: Data.self),
                      let image = ReceiptImagePreparer.prepare(data) else {
                    errorMessage = String(localized: "Couldn't load one of the photos.")
                    phase = .picking
                    return
                }
                images.append(image)
            }
            let provider = settings.provider
            let analysis = try await analyzer.analyze(
                images: images,
                categories: ReceiptImport.categoryOptions(from: budgetStore.categoryGroups)
            )
            usageLog.record(analysis.usage, imageCount: images.count, prices: settings.prices(for: provider))
            let uncategorized = await budgetStore.fetchUncategorizedTransactions()
            drafts = analysis.orders.map { ReceiptDraft(order: $0, uncategorized: uncategorized) }
            detent = .large
            phase = .review
        } catch is CancellationError {
            phase = .picking
        } catch {
            errorMessage = error.localizedDescription
            phase = .picking
        }
    }

    // MARK: Review

    @ViewBuilder private var review: some View {
        if drafts.isEmpty {
            ContentUnavailableView {
                Label(String(localized: "No Orders Found"), systemImage: "doc.text.magnifyingglass")
            } description: {
                Text(String(localized: "The AI model didn't find a receipt or order in these photos."))
            } actions: {
                Button(String(localized: "Try Again")) {
                    selection = []
                    phase = .picking
                }
            }
        } else {
            List {
                if let errorMessage {
                    Section {
                        Text(errorMessage).foregroundStyle(.red)
                    }
                }
                ForEach($drafts) { $draft in
                    Section {
                        Picker(String(localized: "Apply To"), selection: $draft.target) {
                            ForEach(draft.candidates) { transaction in
                                Text(verbatim: candidateLabel(transaction))
                                    .tag(ReceiptTarget.existing(transactionId: transaction.id))
                            }
                            Text(String(localized: "New Transaction")).tag(ReceiptTarget.new)
                            Text(String(localized: "Don't Add")).tag(ReceiptTarget.skip)
                        }
                        ForEach(draft.lines.indices, id: \.self) { index in
                            lineRow($draft.lines[index])
                        }
                    } header: {
                        Text(verbatim: header(for: draft.order))
                    }
                }
            }
            .disabled(isSaving)
        }
    }

    private func lineRow(_ line: Binding<ReceiptCategoryLine>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Picker(selection: line.categoryId) {
                Text(String(localized: "Uncategorized")).tag(String?.none)
                ForEach(budgetStore.categoryGroups.filter { !$0.hidden && !$0.isIncome }) { group in
                    Section {
                        ForEach(group.categories.filter { !$0.hidden }) { category in
                            Text(verbatim: category.name).tag(String?.some(category.id))
                        }
                    } header: {
                        Text(verbatim: group.name)
                    }
                }
            } label: {
                Text(verbatim: budgetStore.formatCurrency(line.wrappedValue.amountCents))
            }
            if !line.wrappedValue.itemNames.isEmpty {
                Text(verbatim: line.wrappedValue.itemNames.joined(separator: ", "))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
    }

    private func header(for order: ReceiptOrder) -> String {
        var parts = [order.payee]
        if let date = order.date {
            parts.append(Transaction.formattedDate(from: date))
        }
        parts.append(budgetStore.formatCurrency(order.totalCents))
        return parts.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private func candidateLabel(_ transaction: Transaction) -> String {
        [transaction.payeeName ?? "", Transaction.formattedDate(from: transaction.date)]
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }

    /// Applies each draft and drops it from the list as it lands, so a retry
    /// after a failure can't write the earlier ones twice.
    private func save() async {
        isSaving = true
        errorMessage = nil
        defer { isSaving = false }
        do {
            for draft in drafts {
                let lines = ReceiptImport.merged(draft.lines)
                switch draft.target {
                case .skip:
                    break
                case .new:
                    try await budgetStore.saveTransaction(
                        ReceiptImport.newTransactionForm(order: draft.order, lines: lines, accountId: accountId)
                    )
                case .existing(let transactionId):
                    if let transaction = draft.candidates.first(where: { $0.id == transactionId }) {
                        if lines.count > 1 {
                            try await budgetStore.saveTransaction(
                                ReceiptImport.splitForm(for: transaction, lines: lines), editing: transaction
                            )
                        } else if let categoryId = lines.first?.categoryId {
                            await budgetStore.setCategory(categoryId, for: [transaction])
                        }
                    }
                }
                drafts.removeAll { $0.id == draft.id }
            }
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
