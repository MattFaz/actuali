import AppIntents
import Foundation

/// Filters incoming messages using the user's include/exclude lists and built-in
/// non-transaction checks before queuing a transaction for review. Kept separate
/// from `ParseAndQueueTransactionIntent` so existing automations and Share Sheet
/// imports keep behaving identically.
struct ImportTransactionMessageIntent: AppIntent {
    static let title: LocalizedStringResource = "Import Transaction from Message"
    static let description = IntentDescription(
        LocalizedStringResource("Filter and queue a bank message for review in Actuali."),
        categoryName: LocalizedStringResource("Transactions")
    )
    static let openAppWhenRun = false

    @Parameter(title: LocalizedStringResource("Message Text"))
    var text: String

    static var parameterSummary: some ParameterSummary {
        Summary("Import transaction from message \(\.$text)")
    }

    enum Outcome: Equatable {
        case queued(PendingImport)
        case skipped(MessageImportFilter.SkipReason)
    }

    static func skippedDialogText(
        for reason: MessageImportFilter.SkipReason,
        locale: Locale,
        bundle: Bundle = .main
    ) -> String {
        switch reason {
        case .excludedTerm:
            String(localized: LocalizedStringResource(
                "Skipped — excluded by filter",
                locale: locale, bundle: bundle
            ))
        case .missingIncludeTerm:
            String(localized: LocalizedStringResource(
                "Skipped — no include term matched",
                locale: locale, bundle: bundle
            ))
        case .notTransaction:
            String(localized: LocalizedStringResource(
                "Skipped — not a transaction",
                locale: locale, bundle: bundle
            ))
        }
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let outcome = try await Self.queueIfTransaction(
            text: text,
            settings: MessageImportFilterSettings(),
            store: BudgetStore.shared,
            pendingImportStore: PendingImportStore.shared
        )

        switch outcome {
        case .queued(let pending):
            return .result(dialog: ParseAndQueueTransactionIntent.dialog(for: pending))
        case .skipped(let reason):
            let message = Self.skippedDialogText(for: reason, locale: .autoupdatingCurrent)
            return .result(dialog: IntentDialog(stringLiteral: message))
        }
    }

    @MainActor
    static func queueIfTransaction(
        text: String,
        settings: MessageImportFilterSettings = MessageImportFilterSettings(),
        store: BudgetStore,
        pendingImportStore: PendingImportStore
    ) async throws -> Outcome {
        // Run the pure pre-filter before loading the budget or waking Foundation Models.
        if let reason = MessageImportFilter.skipReason(for: text, settings: settings) {
            return .skipped(reason)
        }

        await store.ensureBudgetReady()

        guard let budgetId = store.currentBudgetId, store.databaseForLogger != nil else {
            throw LogTransactionError.noBudgetLoaded
        }

        let parsed = await TransactionTextParser.parse(text)
        guard store.currentBudgetId == budgetId else { throw LogTransactionError.noBudgetLoaded }
        guard parsed.isTransaction, let amount = parsed.amount, amount > 0 else {
            return .skipped(.notTransaction)
        }

        let pending = parsed.toPendingImport(originBudgetId: budgetId)
        try pendingImportStore.add(pending)
        return .queued(pending)
    }
}
