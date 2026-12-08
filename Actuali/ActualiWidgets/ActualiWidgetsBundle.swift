import SwiftUI
import WidgetKit

@main
struct ActualiWidgetsBundle: WidgetBundle {
    var body: some Widget {
        CategoryBalanceWidget()
        AccountBalanceWidget()
        NetWorthWidget()
        ToBeBudgetedWidget()
        UpcomingBillsWidget()
        SpendingSummaryWidget()
        RecentTransactionsWidget()
        TopSpendingWidget()
        DailyBurnRateWidget()
        SpendingComparisonWidget()
        LargestTransactionsWidget()
        OverspentAlertsWidget()
        #if canImport(WidgetKit, _version: 749)
        if #available(iOS 27.0, *) {
            OverviewWidget()
        }
        #endif
        QuickAddTransactionWidget()
        SignatureDarkWidget()
        SignatureLightWidget()
        SignatureOldMoneyWidget()
    }
}
