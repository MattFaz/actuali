import SwiftUI
import WidgetKit

@main
struct ActualiWidgetsBundle: WidgetBundle {
    var body: some Widget {
        ActualiWidget()
        NetWorthWidget()
        ToBeBudgetedWidget()
        #if canImport(WidgetKit, _version: 749)
        if #available(iOS 27.0, *) {
            OverviewWidget()
        }
        #endif
        QuickAddTransactionWidget()
        AddTransactionControlWidget()
    }
}
