import AppIntents
import Foundation

enum AddTransactionControlDestination: String, AppEnum {
    case addTransaction

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Destination"
    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .addTransaction: "Add Transaction",
    ]
}

/// Opens Actuali and routes the foreground app to its existing Quick Add sheet.
struct AddTransactionControlIntent: OpenIntent {
    static let title: LocalizedStringResource = "Add Transaction"

    @Parameter(title: "Destination")
    var target: AddTransactionControlDestination

    init() {
        target = .addTransaction
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        NotificationCenter.default.post(name: .actualiAddTransactionControl, object: nil)
        return .result()
    }
}

extension Notification.Name {
    static let actualiAddTransactionControl = Notification.Name("com.mfazz.ActualiOS.add-transaction-control")
}
