import AppIntents
import Foundation

/// Opens Actuali on the add-transaction form from the Lock Screen and Control
/// Center control. A control can't open `actuali://add-transaction` itself: on
/// iOS 18 the system refuses a bare `OpenURLIntent`, and one returned from
/// `perform()` opens the app without delivering the link.
struct AddTransactionControlIntent: AppIntent {
    static let title: LocalizedStringResource = "Add Transaction"
    static let openAppWhenRun = true
    static let isDiscoverable = false

    /// Stored, because the intent can cold-start the app and run before
    /// `ContentView` is there to see the request.
    static let requestedKey = "addTransactionControlRequested"

    /// `openAppWhenRun` runs this in the app's process, so the app's own
    /// defaults are enough.
    @MainActor
    func perform() async throws -> some IntentResult {
        UserDefaults.standard.set(true, forKey: Self.requestedKey)
        return .result()
    }
}
