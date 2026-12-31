import AppIntents
import Foundation

/// Launches Actuali and hands off the Quick Add request through the app group.
struct AddTransactionControlIntent: AppIntent {
    static let title: LocalizedStringResource = "Add Transaction"
    static let openAppWhenRun = true
    static let isDiscoverable = false

    @MainActor
    func perform() async throws -> some IntentResult {
        AddTransactionControlRequest.markPending()
        return .result()
    }
}
