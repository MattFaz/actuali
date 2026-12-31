import AppIntents
import SwiftUI
import WidgetKit

/// A native system control that opens Actuali directly on the Add Transaction form.
struct AddTransactionControlWidget: ControlWidget {
    static let kind = "com.mfazz.ActualiOS.add-transaction"

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: Self.kind) {
            ControlWidgetButton(action: AddTransactionControlIntent()) {
                Label {
                    Text("Add Transaction")
                } icon: {
                    Image("actuali.add")
                }
            }
        }
        .displayName(LocalizedStringResource("Add Transaction"))
        .description(LocalizedStringResource("Quickly open Actuali to record a new transaction."))
    }
}
