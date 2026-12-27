import AppIntents
import Foundation
import UniformTypeIdentifiers

/// Opens the statement reconciliation sheet for a PDF passed from Shortcuts
/// (for example, a Mail automation triggered when a bank statement arrives).
///
/// Reuses the same `NotificationRouter.pendingStatement` flow as Share /
/// "Open in Actuali": if `account` is provided, reconciliation starts right
/// away; otherwise Actuali asks which account to use first.
struct ImportStatementIntent: AppIntent {
    static let title: LocalizedStringResource = "Import Statement PDF"
    static let description = IntentDescription(
        LocalizedStringResource("Open a bank or credit card statement PDF in Actuali to reconcile transactions."),
        categoryName: LocalizedStringResource("Transactions")
    )
    static let openAppWhenRun = true

    @Parameter(
        title: LocalizedStringResource("Statement PDF"),
        supportedContentTypes: [.pdf]
    )
    var file: IntentFile

    @Parameter(title: LocalizedStringResource("Account"))
    var account: AccountEntity?

    static var parameterSummary: some ParameterSummary {
        Summary("Import \(\.$file)") {
            \.$account
        }
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        let store = BudgetStore.shared
        await store.ensureBudgetReady()

        let url = try Self.stagePDFData(file.data, filename: file.filename)
        let resolvedAccount = account.flatMap { entity in
            store.accounts.first { $0.id == entity.id && !$0.closed }
        }
        NotificationRouter.shared.pendingStatement = IncomingStatement(url: url, account: resolvedAccount)
        return .result()
    }

    /// Writes `data` to a unique temporary `.pdf` URL so the reconciler can
    /// read it safely after the intent finishes.
    nonisolated static func stagePDFData(
        _ data: Data,
        filename: String,
        directory: URL = FileManager.default.temporaryDirectory
    ) throws -> URL {
        let base = URL(fileURLWithPath: filename).lastPathComponent
        let sanitized = base.isEmpty ? "statement.pdf" : base
        let withExtension = sanitized.lowercased().hasSuffix(".pdf") ? sanitized : "\(sanitized).pdf"
        let destination = directory.appendingPathComponent("\(UUID().uuidString)-\(withExtension)")
        try data.write(to: destination, options: .atomic)
        return destination
    }
}
