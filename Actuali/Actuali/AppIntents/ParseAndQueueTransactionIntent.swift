import AppIntents
import Foundation
import UniformTypeIdentifiers

/// Parses a shared bank message into transaction fields and queues it in the
/// pending imports inbox for user review. Designed to be called from a
/// Shortcut configured with "Show in Share Sheet" accepting Text.
struct ParseAndQueueTransactionIntent: AppIntent {
    static let title: LocalizedStringResource = "Import Transaction from Text"
    static let description = IntentDescription(
        LocalizedStringResource("Parse a bank message and queue it for review in Actuali."),
        categoryName: LocalizedStringResource("Transactions")
    )
    static let openAppWhenRun = false

    @Parameter(title: LocalizedStringResource("Message Text"))
    var text: String

    static var parameterSummary: some ParameterSummary {
        Summary("Import transaction from \(\.$text)")
    }

    static func dialogText(
        amount: Double?, payee: String?, locale: Locale, bundle: Bundle = .main
    ) -> String {
        let amountText: String
        if let amount {
            let formatter = NumberFormatter()
            formatter.locale = locale
            formatter.numberStyle = .decimal
            formatter.minimumFractionDigits = 2
            formatter.maximumFractionDigits = 2
            amountText = formatter.string(from: NSNumber(value: amount)) ?? "?"
        } else {
            amountText = "?"
        }
        let payeeText = payee ?? String(localized: LocalizedStringResource(
            "Unknown", locale: locale, bundle: bundle
        ))
        return String(localized: LocalizedStringResource(
            "Queued \(amountText) at \(payeeText) for review",
            locale: locale, bundle: bundle
        ))
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let pending = try await Self.queue(
            text: text,
            store: BudgetStore.shared,
            pendingImportStore: PendingImportStore.shared
        )

        return .result(dialog: Self.dialog(for: pending))
    }

    static func dialog(for pending: PendingImport) -> IntentDialog {
        let message = dialogText(
            amount: pending.amount,
            payee: pending.payee,
            locale: .autoupdatingCurrent
        )
        return IntentDialog(stringLiteral: message)
    }

    @MainActor
    static func queue(
        text: String,
        confirmation: Bool = false,
        store: BudgetStore,
        pendingImportStore: PendingImportStore
    ) async throws -> PendingImport {
        await store.ensureBudgetReady()

        guard let budgetId = store.currentBudgetId, store.databaseForLogger != nil else {
            throw LogTransactionError.noBudgetLoaded
        }

        let parsed = if confirmation {
            try await SharedTransaction.parse(text)
        } else {
            await TransactionTextParser.parse(text)
        }
        guard store.currentBudgetId == budgetId else { throw LogTransactionError.noBudgetLoaded }
        let pending = parsed.toPendingImport(originBudgetId: budgetId)
        try pendingImportStore.add(pending)
        return pending
    }
}

struct ImportTransactionEmailIntent: AppIntent {
    static let title: LocalizedStringResource = "Import Transaction from Email"
    static let description = IntentDescription(
        LocalizedStringResource("Share order, booking or payment text for review in Actuali."),
        categoryName: LocalizedStringResource("Transactions")
    )
    static let openAppWhenRun = false

    @Parameter(title: LocalizedStringResource("Message Text"))
    var text: String

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let pending = try await ParseAndQueueTransactionIntent.queue(
            text: text,
            confirmation: true,
            store: BudgetStore.shared,
            pendingImportStore: PendingImportStore.shared
        )
        return .result(dialog: ParseAndQueueTransactionIntent.dialog(for: pending))
    }
}

struct ImportTransactionScreenshotIntent: AppIntent {
    static let title: LocalizedStringResource = "Import Transaction from Screenshot"
    static let description = IntentDescription(
        LocalizedStringResource("Read a screenshot on this device and queue a transaction for review in Actuali."),
        categoryName: LocalizedStringResource("Transactions")
    )
    static let openAppWhenRun = false

    @Parameter(title: LocalizedStringResource("Screenshot"), supportedContentTypes: [.image])
    var screenshot: IntentFile

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let text = try await SharedTransaction.recognize(screenshot.data)
        let pending = try await ParseAndQueueTransactionIntent.queue(
            text: text,
            confirmation: true,
            store: BudgetStore.shared,
            pendingImportStore: PendingImportStore.shared
        )
        return .result(dialog: ParseAndQueueTransactionIntent.dialog(for: pending))
    }
}
