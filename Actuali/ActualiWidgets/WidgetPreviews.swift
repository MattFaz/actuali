import SwiftUI
import WidgetKit

// Preview-only sample entries and previews for every widget, kept out of the
// widget files: the Home Screen widget's types (Signature's are in
// SignatureWidgetPreviews), then the kinds beside it. The gallery and
// placeholders use each entry's `sample`.

extension WidgetFamily {
    /// Older WidgetKit SDKs mark this family unavailable on iOS, so check the
    /// SDK before runtime availability; unsupported previews fall back to Large.
    static var previewExtraLargePortrait: WidgetFamily {
        #if canImport(WidgetKit, _version: 749)
        if #available(iOS 27.0, *) {
            return .systemExtraLargePortrait
        }
        #endif
        return .systemLarge
    }
}

private extension Array {
    /// Preview-only: `count` rows, starting over from the top once these run
    /// out, so the Large and Extra Large Portrait previews overflow their
    /// height and show the fit.
    func cycled(to count: Int) -> [Element] {
        isEmpty ? [] : (0..<count).map { self[$0 % self.count] }
    }
}

// MARK: - CategoryBalance

private extension CategoryBalanceEntry {
    /// Preview-only: 12 rows so Large (8) and Extra Large Portrait (12) are
    /// filled to their provider limits, with every bar status: one overspent
    /// category, one fully spent, two funded, the rest partly spent.
    static func previewSample(
        count: Int, balancesHidden: Bool = false, barStyle: WidgetProgressBarStyle? = WidgetProgressBarStyle()
    ) -> CategoryBalanceEntry {
        let rows: [(String, Int, spent: Double)] = [
            ("🛒 Groceries", 34218, 0.43), ("🍽️ Dining Out", 12350, 0.51), ("🏠 Rent", 0, 1), ("💡 Utilities", 8742, 0.56),
            ("🎉 Fun Money", -4275, 1), ("🚌 Transport", 6000, 0.25), ("💪 Health & Fitness", 2599, 0.74),
            ("📺 Subscriptions", 1497, 0.85), ("👕 Clothing", 15000, 0), ("🎁 Gifts & Donations", 7525, 0.62),
            ("🔨 Home Maintenance", 22010, 0.12), ("🛟 Emergency Fund", 450_000, 0),
        ]
        let format = FloatingPointFormatStyle<Double>.Currency(code: "USD").locale(Locale(identifier: "en_US"))
        return CategoryBalanceEntry(
            date: .now.addingTimeInterval(-300),
            balancesHidden: balancesHidden,
            categories: rows.cycled(to: count).enumerated().map { index, row in
                let state: CategoryProgressState = row.1 < 0 ? .overspent : row.1 == 0 ? .spent : row.spent == 0 ? .funded : .spending
                return WidgetCategoryBalance(
                    id: "preview-\(index)",
                    name: row.0,
                    available: row.1,
                    formattedAvailable: balancesHidden ? "\u{2022}\u{2022}\u{2022}\u{2022}" : (Double(row.1) / 100).formatted(format),
                    // Hidden balances carry no bars in a real snapshot either.
                    progress: balancesHidden ? nil : WidgetCategoryProgress(
                        fill: barStyle?.inverted == true ? 1 - row.spent : row.spent, state: state
                    )
                )
            },
            hasSnapshot: true,
            barStyle: barStyle
        )
    }
}

#Preview("Category Balances Small", as: .systemSmall) {
    ActualiWidget()
} timeline: {
    ActualiEntry(.categoryBalances(.previewSample(count: 1)))
    ActualiEntry(.categoryBalances(.previewSample(count: 1, balancesHidden: true)))
    ActualiEntry(.categoryBalances(CategoryBalanceEntry(date: .now, balancesHidden: false, categories: [], hasSnapshot: true)))
    ActualiEntry(.categoryBalances(CategoryBalanceEntry(date: .now, balancesHidden: false, categories: [], hasSnapshot: false)))
}

#Preview("Category Balances Medium", as: .systemMedium) {
    ActualiWidget()
} timeline: {
    ActualiEntry(.categoryBalances(.previewSample(count: 4)))
    ActualiEntry(.categoryBalances(.previewSample(count: 4, barStyle: nil)))
    ActualiEntry(.categoryBalances(.previewSample(count: 4, barStyle: WidgetProgressBarStyle(inverted: true))))
    ActualiEntry(.categoryBalances(.previewSample(count: 4, balancesHidden: true)))
}

#Preview("Category Balances Large", as: .systemLarge) {
    ActualiWidget()
} timeline: {
    // Ten chosen categories, every one of which Large fits.
    ActualiEntry(.categoryBalances(.previewSample(count: 10)))
    ActualiEntry(.categoryBalances(.previewSample(count: WidgetRowLimits.fitted)))
    ActualiEntry(.categoryBalances(.previewSample(count: WidgetRowLimits.fitted, balancesHidden: true)))
}

#Preview("Category Balances Extra Large Portrait", as: .previewExtraLargePortrait) {
    ActualiWidget()
} timeline: {
    ActualiEntry(.categoryBalances(.previewSample(count: WidgetRowLimits.fitted)))
    ActualiEntry(.categoryBalances(.previewSample(count: WidgetRowLimits.fitted, balancesHidden: true)))
}

// MARK: - AccountBalance

private extension AccountBalanceEntry {
    /// Preview-only: 12 rows so Large (8) and Extra Large Portrait (12) are
    /// filled to their provider limits, with negative credit and debt balances.
    static func previewSample(count: Int, balancesHidden: Bool = false) -> AccountBalanceEntry {
        let rows: [(String, String, Int)] = [
            ("Everyday Checking", "checking", 245_300), ("High-Yield Savings", "savings", 1_500_000),
            ("Rewards Credit Card", "credit", -42150), ("Brokerage", "investment", 3_200_000),
            ("Joint Checking", "checking", 98750), ("Holiday Savings", "savings", 120_000),
            ("Travel Card", "credit", -8999), ("Home Mortgage", "mortgage", -32_500_000),
            ("Car Loan", "debt", -1_250_000), ("Retirement", "investment", 8_450_000),
            ("Cash Wallet", "other", 6500), ("Emergency Fund", "savings", 450_000),
        ]
        let format = FloatingPointFormatStyle<Double>.Currency(code: "USD").locale(Locale(identifier: "en_US"))
        return AccountBalanceEntry(
            date: .now.addingTimeInterval(-300),
            balancesHidden: balancesHidden,
            accounts: rows.cycled(to: count).enumerated().map { index, row in
                WidgetAccountBalance(
                    id: "preview-\(index)",
                    name: row.0,
                    balance: row.2,
                    formattedBalance: balancesHidden ? "\u{2022}\u{2022}\u{2022}\u{2022}" : (Double(row.2) / 100).formatted(format),
                    type: row.1,
                    offBudget: false
                )
            },
            hasSnapshot: true
        )
    }
}

#Preview("Account Balances Small", as: .systemSmall) {
    ActualiWidget()
} timeline: {
    ActualiEntry(.accountBalances(.previewSample(count: 1)))
    ActualiEntry(.accountBalances(.previewSample(count: 1, balancesHidden: true)))
    ActualiEntry(.accountBalances(AccountBalanceEntry(date: .now, balancesHidden: false, accounts: [], hasSnapshot: true)))
    ActualiEntry(.accountBalances(AccountBalanceEntry(date: .now, balancesHidden: false, accounts: [], hasSnapshot: false)))
}

#Preview("Account Balances Medium", as: .systemMedium) {
    ActualiWidget()
} timeline: {
    ActualiEntry(.accountBalances(.previewSample(count: 4)))
    ActualiEntry(.accountBalances(.previewSample(count: 4, balancesHidden: true)))
}

#Preview("Account Balances Large", as: .systemLarge) {
    ActualiWidget()
} timeline: {
    ActualiEntry(.accountBalances(.previewSample(count: WidgetRowLimits.fitted)))
    ActualiEntry(.accountBalances(.previewSample(count: WidgetRowLimits.fitted, balancesHidden: true)))
}

#Preview("Account Balances Extra Large Portrait", as: .previewExtraLargePortrait) {
    ActualiWidget()
} timeline: {
    ActualiEntry(.accountBalances(.previewSample(count: WidgetRowLimits.fitted)))
    ActualiEntry(.accountBalances(.previewSample(count: WidgetRowLimits.fitted, balancesHidden: true)))
}

// MARK: - NetWorth

private extension NetWorthEntry {
    /// Preview-only: 10 rows so Large (6) and Extra Large Portrait (10) are
    /// filled to their provider limits, with negative credit and debt balances.
    static func previewSample(count: Int, balancesHidden: Bool = false) -> NetWorthEntry {
        let rows: [(String, Int, String)] = [
            ("Everyday Checking", 245_300, "checking"), ("High-Yield Savings", 1_500_000, "savings"),
            ("Rewards Credit Card", -42150, "credit"), ("Joint Checking", 98750, "checking"),
            ("Holiday Savings", 120_000, "savings"), ("Travel Card", -8999, "credit"),
            ("Home Mortgage", -32_500_000, "mortgage"), ("Car Loan", -1_250_000, "debt"),
            ("Cash Wallet", 6500, "other"), ("Emergency Fund", 450_000, "savings"),
        ]
        let format = FloatingPointFormatStyle<Double>.Currency(code: "USD").locale(Locale(identifier: "en_US"))
        let masked = "\u{2022}\u{2022}\u{2022}\u{2022}"
        let shown = rows.cycled(to: count)
        let total = shown.reduce(0) { $0 + $1.1 }
        return NetWorthEntry(
            date: .now.addingTimeInterval(-300),
            balancesHidden: balancesHidden,
            netWorth: total,
            formattedNetWorth: balancesHidden ? masked : (Double(total) / 100).formatted(format),
            accounts: shown.enumerated().map { index, row in
                WidgetAccountBalance(
                    id: "preview-\(index)",
                    name: row.0,
                    balance: row.1,
                    formattedBalance: balancesHidden ? masked : (Double(row.1) / 100).formatted(format),
                    type: row.2,
                    offBudget: false
                )
            },
            hasSnapshot: true
        )
    }
}

#Preview("Net Worth Small", as: .systemSmall) {
    ActualiWidget()
} timeline: {
    ActualiEntry(.netWorth(.previewSample(count: 3)))
    ActualiEntry(.netWorth(.previewSample(count: 3, balancesHidden: true)))
    ActualiEntry(.netWorth(NetWorthEntry(date: .now, balancesHidden: false, netWorth: nil, formattedNetWorth: nil, accounts: [], hasSnapshot: false)))
}

#Preview("Net Worth Medium", as: .systemMedium) {
    ActualiWidget()
} timeline: {
    ActualiEntry(.netWorth(.previewSample(count: 3)))
    ActualiEntry(.netWorth(.previewSample(count: 3, balancesHidden: true)))
    // Every account off-budget: a total, but no rows under it.
    ActualiEntry(.netWorth(NetWorthEntry(date: .now, balancesHidden: false, netWorth: 900_000, formattedNetWorth: "$9,000.00", accounts: [], hasSnapshot: true)))
    ActualiEntry(.netWorth(NetWorthEntry(date: .now, balancesHidden: false, netWorth: nil, formattedNetWorth: nil, accounts: [], hasSnapshot: false)))
}

#Preview("Net Worth Large", as: .systemLarge) {
    ActualiWidget()
} timeline: {
    ActualiEntry(.netWorth(.previewSample(count: WidgetRowLimits.fitted)))
    ActualiEntry(.netWorth(.previewSample(count: WidgetRowLimits.fitted, balancesHidden: true)))
}

#Preview("Net Worth Extra Large Portrait", as: .previewExtraLargePortrait) {
    ActualiWidget()
} timeline: {
    ActualiEntry(.netWorth(.previewSample(count: WidgetRowLimits.fitted)))
    ActualiEntry(.netWorth(.previewSample(count: WidgetRowLimits.fitted, balancesHidden: true)))
}

// The Net Worth kind itself: the Lock Screen families.
#Preview("Net Worth Rectangular", as: .accessoryRectangular) {
    NetWorthWidget()
} timeline: {
    NetWorthEntry.sample
    NetWorthEntry.previewSample(count: 3, balancesHidden: true)
}

#Preview("Net Worth Circular", as: .accessoryCircular) {
    NetWorthWidget()
} timeline: {
    NetWorthEntry.sample
}

#Preview("Net Worth Inline", as: .accessoryInline) {
    NetWorthWidget()
} timeline: {
    NetWorthEntry.sample
}

// MARK: - ToBeBudgeted

private extension ToBeBudgetedEntry {
    /// Preview-only: enough unbudgeted rows to fill Large (5) and Extra Large
    /// Portrait (8), with one overspent category.
    static func previewSample(count: Int, balancesHidden: Bool = false, tracking: Bool = false) -> ToBeBudgetedEntry {
        let rows: [(String, Int)] = [
            ("🎁 Gifts", 0), ("🔨 Home Maintenance", 12500), ("👕 Clothing", -2350), ("📺 Subscriptions", 0),
            ("🤝 Charitable Giving", 4000), ("🐾 Pet Supplies", 0), ("🏖️ Vacation Fund", 60000), ("🎨 Hobbies", 1500),
        ]
        let format = FloatingPointFormatStyle<Double>.Currency(code: "USD").locale(Locale(identifier: "en_US"))
        let masked = "\u{2022}\u{2022}\u{2022}\u{2022}"
        func shown(_ cents: Int) -> String {
            balancesHidden ? masked : (Double(cents) / 100).formatted(format)
        }
        return ToBeBudgetedEntry(
            date: .now.addingTimeInterval(-300),
            balancesHidden: balancesHidden,
            toBudget: tracking ? nil : 52340,
            formattedToBudget: tracking ? nil : shown(52340),
            formattedTotalBudgeted: shown(320_000),
            formattedTotalSpending: shown(184_200),
            unbudgeted: rows.cycled(to: count).enumerated().map { index, row in
                WidgetCategoryBalance(
                    id: "preview-\(index)", name: row.0, available: row.1,
                    formattedAvailable: shown(row.1), budgeted: 0
                )
            },
            hasSnapshot: true,
            isTrackingBudget: tracking
        )
    }
}

#Preview("To Be Budgeted Small", as: .systemSmall) {
    ActualiWidget()
} timeline: {
    ActualiEntry(.toBeBudgeted(.previewSample(count: 0)))
    ActualiEntry(.toBeBudgeted(.previewSample(count: 0, balancesHidden: true)))
    ActualiEntry(.toBeBudgeted(.previewSample(count: 0, tracking: true)))
    ActualiEntry(.toBeBudgeted(ToBeBudgetedEntry(
        date: .now, balancesHidden: false, toBudget: nil, formattedToBudget: nil, formattedTotalBudgeted: nil,
        formattedTotalSpending: nil, unbudgeted: [], hasSnapshot: false, isTrackingBudget: false
    )))
}

#Preview("To Be Budgeted Medium", as: .systemMedium) {
    ActualiWidget()
} timeline: {
    ActualiEntry(.toBeBudgeted(.previewSample(count: 0)))
    ActualiEntry(.toBeBudgeted(.previewSample(count: 0, balancesHidden: true)))
    ActualiEntry(.toBeBudgeted(.previewSample(count: 0, tracking: true)))
}

#Preview("To Be Budgeted Large", as: .systemLarge) {
    ActualiWidget()
} timeline: {
    ActualiEntry(.toBeBudgeted(.previewSample(count: WidgetRowLimits.fitted)))
    ActualiEntry(.toBeBudgeted(.previewSample(count: WidgetRowLimits.fitted, balancesHidden: true)))
    ActualiEntry(.toBeBudgeted(.previewSample(count: 0)))
}

#Preview("To Be Budgeted Extra Large Portrait", as: .previewExtraLargePortrait) {
    ActualiWidget()
} timeline: {
    ActualiEntry(.toBeBudgeted(.previewSample(count: WidgetRowLimits.fitted)))
    ActualiEntry(.toBeBudgeted(.previewSample(count: WidgetRowLimits.fitted, balancesHidden: true)))
}

// The To Be Budgeted kind itself: the Lock Screen families.
#Preview("To Be Budgeted Rectangular", as: .accessoryRectangular) {
    ToBeBudgetedWidget()
} timeline: {
    ToBeBudgetedEntry.sample
    ToBeBudgetedEntry.previewSample(count: 0, tracking: true)
}

#Preview("To Be Budgeted Circular", as: .accessoryCircular) {
    ToBeBudgetedWidget()
} timeline: {
    ToBeBudgetedEntry.sample
}

#Preview("To Be Budgeted Inline", as: .accessoryInline) {
    ToBeBudgetedWidget()
} timeline: {
    ToBeBudgetedEntry.sample
}

// MARK: - UpcomingBills

private extension UpcomingBillsEntry {
    /// Preview-only: 12 bills so Medium (3), Large (6), and Extra Large
    /// Portrait (12) are filled to their provider limits, with overdue, due, and income rows.
    static func previewSample(count: Int, balancesHidden: Bool = false) -> UpcomingBillsEntry {
        let rows: [(String, Int, Int, Int, WidgetBillItem.Status)] = [
            ("Car Insurance", -14250, 11, 22, .overdue), ("Electric Utility", -8500, 11, 25, .due),
            ("Internet", -6000, 11, 27, .upcoming), ("Paycheck", 245_000, 11, 28, .upcoming),
            ("Rent", -120_000, 12, 1, .upcoming), ("Streaming Subscription Bundle", -2299, 12, 2, .upcoming),
            ("Phone", -4500, 12, 4, .upcoming), ("Gym Membership", -3999, 12, 5, .upcoming),
            ("Water & Sewer", -5120, 12, 8, .upcoming), ("Student Loan", -32000, 12, 10, .upcoming),
            ("Credit Card Payment", -50000, 12, 12, .upcoming), ("Cloud Storage", -299, 12, 14, .upcoming),
        ]
        let format = FloatingPointFormatStyle<Double>.Currency(code: "USD").locale(Locale(identifier: "en_US"))
        return UpcomingBillsEntry(
            date: .now.addingTimeInterval(-300),
            balancesHidden: balancesHidden,
            bills: rows.cycled(to: count).enumerated().map { index, row in
                WidgetBillItem(
                    id: "preview-\(index)",
                    title: row.0,
                    amount: row.1,
                    formattedAmount: balancesHidden ? "\u{2022}\u{2022}\u{2022}\u{2022}" : (Double(abs(row.1)) / 100).formatted(format),
                    dueDay: row.3,
                    dueMonth: row.2,
                    dueYear: 2026,
                    status: row.4
                )
            },
            hasSnapshot: true
        )
    }
}

#Preview("Upcoming Bills Small", as: .systemSmall) {
    ActualiWidget()
} timeline: {
    ActualiEntry(.upcomingBills(.previewSample(count: 1)))
    ActualiEntry(.upcomingBills(.previewSample(count: 1, balancesHidden: true)))
    ActualiEntry(.upcomingBills(UpcomingBillsEntry(date: .now, balancesHidden: false, bills: [], hasSnapshot: true)))
    ActualiEntry(.upcomingBills(UpcomingBillsEntry(date: .now, balancesHidden: false, bills: [], hasSnapshot: false)))
}

#Preview("Upcoming Bills Medium", as: .systemMedium) {
    ActualiWidget()
} timeline: {
    ActualiEntry(.upcomingBills(.previewSample(count: 3)))
    ActualiEntry(.upcomingBills(.previewSample(count: 3, balancesHidden: true)))
}

#Preview("Upcoming Bills Large", as: .systemLarge) {
    ActualiWidget()
} timeline: {
    ActualiEntry(.upcomingBills(.previewSample(count: WidgetRowLimits.fitted)))
    ActualiEntry(.upcomingBills(.previewSample(count: WidgetRowLimits.fitted, balancesHidden: true)))
}

#Preview("Upcoming Bills Extra Large Portrait", as: .previewExtraLargePortrait) {
    ActualiWidget()
} timeline: {
    ActualiEntry(.upcomingBills(.previewSample(count: WidgetRowLimits.fitted)))
    ActualiEntry(.upcomingBills(.previewSample(count: WidgetRowLimits.fitted, balancesHidden: true)))
}

// MARK: - SpendingSummary

private extension SpendingSummaryEntry {
    /// Preview-only: enough rows to fill Large (5) and Extra Large Portrait
    /// (8), with one overspent category; `overbudget` pushes spending past
    /// the budget to show the red state.
    static func previewSample(count: Int, balancesHidden: Bool = false, overbudget: Bool = false) -> SpendingSummaryEntry {
        let rows: [(String, Int)] = [
            ("🛒 Groceries", 34218), ("🍽️ Dining Out", 12350), ("🏠 Rent", 0), ("💡 Utilities", 8742),
            ("🎉 Fun Money", -4275), ("🚌 Transport", 6000), ("💪 Health & Fitness", 2599), ("📺 Subscriptions", 1497),
        ]
        let format = FloatingPointFormatStyle<Double>.Currency(code: "USD").locale(Locale(identifier: "en_US"))
        func shown(_ cents: Int) -> String {
            balancesHidden ? "\u{2022}\u{2022}\u{2022}\u{2022}" : (Double(cents) / 100).formatted(format)
        }
        let spent = overbudget ? -352_475 : -184_200
        var snapshot = WidgetSnapshot(month: "", generatedAt: .now, balancesHidden: balancesHidden, categories: [])
        snapshot.totalSpent = spent
        snapshot.totalBudgeted = 320_000
        return SpendingSummaryEntry(
            date: .now.addingTimeInterval(-300),
            balancesHidden: balancesHidden,
            spentFraction: snapshot.spentFraction,
            isOverbudget: snapshot.isOverbudget,
            formattedTotalSpent: shown(spent),
            formattedTotalBudgeted: shown(320_000),
            formattedTotalBudgetedWholeUnits: balancesHidden ? "\u{2022}\u{2022}\u{2022}\u{2022}" : "$3,200",
            formattedTotalIncome: shown(450_000),
            categories: rows.cycled(to: count).enumerated().map { index, row in
                WidgetCategoryBalance(id: "preview-\(index)", name: row.0, available: row.1, formattedAvailable: shown(row.1))
            },
            hasSnapshot: true
        )
    }
}

#Preview("Monthly Spending Small", as: .systemSmall) {
    ActualiWidget()
} timeline: {
    ActualiEntry(.monthlySpending(.previewSample(count: 0)))
    ActualiEntry(.monthlySpending(.previewSample(count: 0, overbudget: true)))
    ActualiEntry(.monthlySpending(.previewSample(count: 0, balancesHidden: true)))
    ActualiEntry(.monthlySpending(SpendingSummaryEntry(
        date: .now, balancesHidden: false, spentFraction: 0, isOverbudget: false, formattedTotalSpent: nil,
        formattedTotalBudgeted: nil, formattedTotalBudgetedWholeUnits: nil, formattedTotalIncome: nil, categories: [],
        hasSnapshot: false
    )))
}

#Preview("Monthly Spending Medium", as: .systemMedium) {
    ActualiWidget()
} timeline: {
    ActualiEntry(.monthlySpending(.previewSample(count: 0)))
    ActualiEntry(.monthlySpending(.previewSample(count: 0, overbudget: true)))
    ActualiEntry(.monthlySpending(.previewSample(count: 0, balancesHidden: true)))
}

#Preview("Monthly Spending Large", as: .systemLarge) {
    ActualiWidget()
} timeline: {
    ActualiEntry(.monthlySpending(.previewSample(count: WidgetRowLimits.fitted)))
    ActualiEntry(.monthlySpending(.previewSample(count: WidgetRowLimits.fitted, overbudget: true)))
    ActualiEntry(.monthlySpending(.previewSample(count: WidgetRowLimits.fitted, balancesHidden: true)))
    ActualiEntry(.monthlySpending(.previewSample(count: 0)))
}

#Preview("Monthly Spending Extra Large Portrait", as: .previewExtraLargePortrait) {
    ActualiWidget()
} timeline: {
    ActualiEntry(.monthlySpending(.previewSample(count: WidgetRowLimits.fitted)))
    ActualiEntry(.monthlySpending(.previewSample(count: WidgetRowLimits.fitted, overbudget: true)))
    ActualiEntry(.monthlySpending(.previewSample(count: WidgetRowLimits.fitted, balancesHidden: true)))
}

// MARK: - RecentTransactions

private extension RecentTransactionsEntry {
    /// Preview-only: long payee and category names plus a four-digit income
    /// amount, so truncation always lands on the names. 12 rows so Large (8)
    /// and Extra Large Portrait (12) fill to their provider limits.
    static func previewSample(count: Int, balancesHidden: Bool = false) -> RecentTransactionsEntry {
        let rows: [(String, String, Int, Int)] = [
            ("Corner Café & Bakery", "🍽️ Dining Out", -1250, 20_261_124),
            ("Fresh Market Grocery", "🛒 Groceries", -6342, 20_261_123),
            ("Acme Corporation Payroll", "💰 Income", 245_000, 20_261_121),
            ("City Transit Authority", "🚌 Transport", -275, 20_261_120),
            ("Streaming Subscription Bundle", "📺 Subscriptions", -2299, 20_261_118),
            ("Hardware Depot", "🔨 Home Maintenance", -8915, 20_261_117),
            ("Neighbourhood Pharmacy", "💪 Health & Fitness", -1840, 20_261_116),
            ("City Power & Light", "💡 Utilities", -11260, 20_261_115),
            ("Bookshop on Main", "🎉 Fun Money", -2400, 20_261_114),
            ("Sunday Farmers Market", "🛒 Groceries", -3150, 20_261_113),
            ("Refund: Outdoor Gear Co", "👕 Clothing", 4999, 20_261_112),
            ("Petrol Station", "🚌 Transport", -6020, 20_261_111),
        ]
        let format = FloatingPointFormatStyle<Double>.Currency(code: "USD").locale(Locale(identifier: "en_US"))
        return RecentTransactionsEntry(
            date: .now.addingTimeInterval(-300),
            balancesHidden: balancesHidden,
            transactions: rows.cycled(to: count).enumerated().map { index, row in
                WidgetTransaction(
                    id: "preview-\(index)",
                    payeeName: row.0,
                    // Mirrors the snapshot, which blanks a hidden category's name; the masked preview stands in one.
                    categoryName: balancesHidden && index == 1 ? nil : row.1,
                    amount: balancesHidden ? 0 : row.2,
                    formattedAmount: balancesHidden ? "\u{2022}\u{2022}\u{2022}\u{2022}" : (Double(row.2) / 100).formatted(format),
                    date: row.3
                )
            },
            hasSnapshot: true
        )
    }
}

#Preview("Recent Transactions Small", as: .systemSmall) {
    ActualiWidget()
} timeline: {
    ActualiEntry(.recentTransactions(.previewSample(count: 3)))
    ActualiEntry(.recentTransactions(.previewSample(count: 3, balancesHidden: true)))
    ActualiEntry(.recentTransactions(RecentTransactionsEntry(date: .now, balancesHidden: false, transactions: [], hasSnapshot: true)))
}

#Preview("Recent Transactions Medium", as: .systemMedium) {
    ActualiWidget()
} timeline: {
    ActualiEntry(.recentTransactions(.previewSample(count: 5)))
    ActualiEntry(.recentTransactions(.previewSample(count: 5, balancesHidden: true)))
}

#Preview("Recent Transactions Large", as: .systemLarge) {
    ActualiWidget()
} timeline: {
    ActualiEntry(.recentTransactions(.previewSample(count: WidgetRowLimits.fitted)))
    ActualiEntry(.recentTransactions(.previewSample(count: WidgetRowLimits.fitted, balancesHidden: true)))
    ActualiEntry(.recentTransactions(.previewSample(count: 2)))
    ActualiEntry(.recentTransactions(RecentTransactionsEntry(date: .now, balancesHidden: false, transactions: [], hasSnapshot: false)))
}

#Preview("Recent Transactions Extra Large Portrait", as: .previewExtraLargePortrait) {
    ActualiWidget()
} timeline: {
    ActualiEntry(.recentTransactions(.previewSample(count: WidgetRowLimits.fitted)))
    ActualiEntry(.recentTransactions(.previewSample(count: WidgetRowLimits.fitted, balancesHidden: true)))
}

// MARK: - TopSpending

private extension TopSpendingEntry {
    /// Preview-only: a long category name, a four-digit amount, and one
    /// overspent category, so truncation lands on the name. 8 rows so Large
    /// (5) and Extra Large Portrait (8) fill to their provider limits.
    static func previewSample(count: Int, balancesHidden: Bool = false) -> TopSpendingEntry {
        let rows: [(String, Int, Int)] = [
            ("🛒 Groceries & Household Supplies", 60000, -123_456),
            ("🍽️ Dining Out", 20000, -21550),
            ("🚌 Transport", 10000, -6000),
            ("💡 Utilities", 15000, -11260),
            ("📺 Subscriptions & Streaming", 5000, -4597),
            ("💪 Health & Fitness", 8000, -3840),
            ("🔨 Home Maintenance", 10000, -2915),
            ("🎉 Fun Money", 5000, -2400),
        ]
        let format = FloatingPointFormatStyle<Double>.Currency(code: "USD").locale(Locale(identifier: "en_US"))
        let mask = "\u{2022}\u{2022}\u{2022}\u{2022}"
        let text: (Int) -> String = { balancesHidden ? mask : (Double($0) / 100).formatted(format) }
        return TopSpendingEntry(
            date: .now.addingTimeInterval(-300),
            balancesHidden: balancesHidden,
            categories: rows.cycled(to: count).enumerated().map { index, row in
                WidgetCategoryBalance(
                    id: "preview-\(index)",
                    name: row.0,
                    available: row.1 + row.2,
                    formattedAvailable: text(row.1 + row.2),
                    budgeted: row.1,
                    spent: balancesHidden ? 0 : row.2,
                    formattedSpent: text(-row.2),
                    formattedBudgeted: text(row.1)
                )
            },
            hasSnapshot: true
        )
    }
}

#Preview("Top Spending Small", as: .systemSmall) {
    ActualiWidget()
} timeline: {
    ActualiEntry(.topSpending(.previewSample(count: 1)))
    ActualiEntry(.topSpending(TopSpendingEntry(date: .now, balancesHidden: false, categories: [TopSpendingEntry.sample.categories[1]], hasSnapshot: true)))
    ActualiEntry(.topSpending(.previewSample(count: 1, balancesHidden: true)))
    ActualiEntry(.topSpending(TopSpendingEntry(date: .now, balancesHidden: false, categories: [], hasSnapshot: true)))
}

#Preview("Top Spending Medium", as: .systemMedium) {
    ActualiWidget()
} timeline: {
    ActualiEntry(.topSpending(.previewSample(count: 3)))
    ActualiEntry(.topSpending(.previewSample(count: 3, balancesHidden: true)))
    ActualiEntry(.topSpending(TopSpendingEntry(date: .now, balancesHidden: false, categories: [], hasSnapshot: false)))
}

#Preview("Top Spending Large", as: .systemLarge) {
    ActualiWidget()
} timeline: {
    ActualiEntry(.topSpending(.previewSample(count: WidgetRowLimits.fitted)))
    ActualiEntry(.topSpending(.previewSample(count: WidgetRowLimits.fitted, balancesHidden: true)))
    ActualiEntry(.topSpending(.previewSample(count: 2)))
    ActualiEntry(.topSpending(TopSpendingEntry(date: .now, balancesHidden: false, categories: [], hasSnapshot: true)))
}

#Preview("Top Spending Extra Large Portrait", as: .previewExtraLargePortrait) {
    ActualiWidget()
} timeline: {
    ActualiEntry(.topSpending(.previewSample(count: WidgetRowLimits.fitted)))
    ActualiEntry(.topSpending(.previewSample(count: WidgetRowLimits.fitted, balancesHidden: true)))
}

// MARK: - DailyBurnRate

private extension DailyBurnRateEntry {
    /// Preview-only: four-digit amounts so the scale-down shows up.
    static func previewSample(overbudget: Bool = false, balancesHidden: Bool = false) -> DailyBurnRateEntry {
        let mask = "\u{2022}\u{2022}\u{2022}\u{2022}"
        return DailyBurnRateEntry(
            date: .now.addingTimeInterval(-300),
            formattedAverageSpendPerDay: balancesHidden ? mask : "$1,234.56",
            formattedSafeDailyRate: balancesHidden ? mask : (overbudget ? "$0.00" : "$987.65"),
            isOverbudget: overbudget && !balancesHidden,
            formattedProjectedSpending: balancesHidden ? mask : "$37,036.80",
            formattedAverageSpendPerWeek: balancesHidden ? mask : "$8,641.92",
            formattedSafeWeeklyRate: balancesHidden ? mask : (overbudget ? "$0.00" : "$6,913.55"),
            daysElapsed: 10,
            daysRemaining: 21,
            monthProgress: 10.0 / 30
        )
    }
}

#Preview("Daily Burn Rate Small", as: .systemSmall) {
    ActualiWidget()
} timeline: {
    ActualiEntry(.dailyBurnRate(.previewSample()))
    ActualiEntry(.dailyBurnRate(.previewSample(balancesHidden: true)))
    ActualiEntry(.dailyBurnRate(DailyBurnRateEntry(date: .now, formattedAverageSpendPerDay: nil, formattedSafeDailyRate: nil, isOverbudget: false)))
}

#Preview("Daily Burn Rate Medium", as: .systemMedium) {
    ActualiWidget()
} timeline: {
    ActualiEntry(.dailyBurnRate(.previewSample()))
    ActualiEntry(.dailyBurnRate(.previewSample(overbudget: true)))
    ActualiEntry(.dailyBurnRate(.previewSample(balancesHidden: true)))
    ActualiEntry(.dailyBurnRate(DailyBurnRateEntry(date: .now, formattedAverageSpendPerDay: "$12.00", formattedSafeDailyRate: nil, isOverbudget: false)))
    ActualiEntry(.dailyBurnRate(DailyBurnRateEntry(date: .now, formattedAverageSpendPerDay: nil, formattedSafeDailyRate: nil, isOverbudget: false)))
}

#Preview("Daily Burn Rate Large", as: .systemLarge) {
    ActualiWidget()
} timeline: {
    ActualiEntry(.dailyBurnRate(.previewSample()))
    ActualiEntry(.dailyBurnRate(.previewSample(overbudget: true)))
    ActualiEntry(.dailyBurnRate(.previewSample(balancesHidden: true)))
    ActualiEntry(.dailyBurnRate(DailyBurnRateEntry(date: .now, formattedAverageSpendPerDay: nil, formattedSafeDailyRate: nil, isOverbudget: false)))
}

#Preview("Daily Burn Rate Extra Large Portrait", as: .previewExtraLargePortrait) {
    ActualiWidget()
} timeline: {
    ActualiEntry(.dailyBurnRate(.previewSample()))
    ActualiEntry(.dailyBurnRate(.previewSample(overbudget: true)))
    ActualiEntry(.dailyBurnRate(.previewSample(balancesHidden: true)))
    ActualiEntry(.dailyBurnRate(DailyBurnRateEntry(date: .now, formattedAverageSpendPerDay: nil, formattedSafeDailyRate: nil, isOverbudget: false)))
}

// MARK: - SpendingComparison

private extension SpendingComparisonEntry {
    /// Preview-only: four-digit amounts so the scale-down shows up.
    static func previewSample(trend: WidgetSnapshot.SpendingTrend, balancesHidden: Bool = false) -> SpendingComparisonEntry {
        let mask = "\u{2022}\u{2022}\u{2022}\u{2022}"
        let (difference, percent): (String, String?) = switch trend {
        case .more: ("$1,234.56", "+50%")
        case .less: ("-$617.28", "-20%")
        case .same: ("$0.00", "0%")
        }
        return SpendingComparisonEntry(
            date: .now.addingTimeInterval(-300),
            formattedThisMonth: balancesHidden ? mask : "$3,703.68",
            formattedLastMonth: balancesHidden ? mask : "$2,469.12",
            formattedDifference: balancesHidden ? mask : difference,
            formattedPercentChange: balancesHidden ? mask : percent,
            trend: balancesHidden ? nil : trend,
            hasSnapshot: true,
            movers: previewMovers.cycled(to: WidgetRowLimits.fitted).enumerated().map { index, mover in
                let (name, change) = mover
                let formatted = (Double(change) / 100).formatted(.currency(code: "USD").locale(Locale(identifier: "en_US")))
                return Mover(
                    category: WidgetCategoryBalance(
                        id: "preview-\(index)", name: name, available: 0, formattedAvailable: "",
                        spendingDifference: balancesHidden ? 0 : change,
                        formattedSpendingDifference: balancesHidden ? mask : formatted
                    ),
                    trend: balancesHidden ? nil : (change > 0 ? .more : .less)
                )
            }
        )
    }

    /// A long name so truncation lands on it, and a four-digit change.
    private static let previewMovers = [
        ("🛒 Groceries & Household Supplies", 123_456),
        ("🍽️ Dining Out", -21550),
        ("🚌 Transport", 6000),
        ("📺 Subscriptions & Streaming", -4597),
    ]

    static let noMovers = SpendingComparisonEntry(
        date: .now, formattedThisMonth: "$400.00", formattedLastMonth: "$400.00", formattedDifference: "$0.00",
        formattedPercentChange: "0%", trend: .same, hasSnapshot: true
    )

    static let noLastMonth = SpendingComparisonEntry(
        date: .now, formattedThisMonth: "$12.00", formattedLastMonth: nil, formattedDifference: nil,
        formattedPercentChange: nil, trend: nil, hasSnapshot: true
    )
}

#Preview("Spending vs Last Month Small", as: .systemSmall) {
    ActualiWidget()
} timeline: {
    ActualiEntry(.spendingVsLastMonth(.previewSample(trend: .more)))
    ActualiEntry(.spendingVsLastMonth(.previewSample(trend: .less)))
    ActualiEntry(.spendingVsLastMonth(.previewSample(trend: .more, balancesHidden: true)))
    ActualiEntry(.spendingVsLastMonth(SpendingComparisonEntry.noLastMonth))
    ActualiEntry(.spendingVsLastMonth(.empty))
}

#Preview("Spending vs Last Month Medium", as: .systemMedium) {
    ActualiWidget()
} timeline: {
    ActualiEntry(.spendingVsLastMonth(.previewSample(trend: .more)))
    ActualiEntry(.spendingVsLastMonth(.previewSample(trend: .less)))
    ActualiEntry(.spendingVsLastMonth(.previewSample(trend: .same)))
    ActualiEntry(.spendingVsLastMonth(SpendingComparisonEntry.noLastMonth))
    ActualiEntry(.spendingVsLastMonth(.previewSample(trend: .more, balancesHidden: true)))
    ActualiEntry(.spendingVsLastMonth(.empty))
}

#Preview("Spending vs Last Month Large", as: .systemLarge) {
    ActualiWidget()
} timeline: {
    ActualiEntry(.spendingVsLastMonth(.previewSample(trend: .more)))
    ActualiEntry(.spendingVsLastMonth(.previewSample(trend: .less)))
    ActualiEntry(.spendingVsLastMonth(SpendingComparisonEntry.noMovers))
    ActualiEntry(.spendingVsLastMonth(.previewSample(trend: .more, balancesHidden: true)))
    ActualiEntry(.spendingVsLastMonth(SpendingComparisonEntry.noLastMonth))
    ActualiEntry(.spendingVsLastMonth(.empty))
}

#Preview("Spending vs Last Month Extra Large Portrait", as: .previewExtraLargePortrait) {
    ActualiWidget()
} timeline: {
    ActualiEntry(.spendingVsLastMonth(.previewSample(trend: .more)))
    ActualiEntry(.spendingVsLastMonth(SpendingComparisonEntry.noMovers))
    ActualiEntry(.spendingVsLastMonth(.previewSample(trend: .more, balancesHidden: true)))
    ActualiEntry(.spendingVsLastMonth(SpendingComparisonEntry.noLastMonth))
    ActualiEntry(.spendingVsLastMonth(.empty))
}

// MARK: - LargestTransactions

private extension LargestTransactionsEntry {
    /// Preview-only: long payee and category names plus a four-digit amount,
    /// so truncation always lands on the names. Hidden rows arrive newest
    /// first, as the snapshot orders them.
    static func previewSample(count: Int, balancesHidden: Bool = false) -> LargestTransactionsEntry {
        let mask = "\u{2022}\u{2022}\u{2022}\u{2022}"
        let largestFirst: [(String, String, Int, Int)] = [
            ("Riverside Apartments Management", "🏠 Rent", -145_000, 20_261_101),
            ("Fresh Market Grocery", "🛒 Groceries", -18342, 20_261_118),
            ("City Power & Light Company", "💡 Utilities", -9611, 20_261_109),
            ("Northside Auto Repair", "🔧 Car Maintenance", -8450, 20_261_112),
            ("Lumen Internet", "💡 Utilities", -6999, 20_261_105),
            ("Corner Café", "🍽️ Dining Out", -4215, 20_261_120),
            ("Metro Transit", "🚌 Transport", -3500, 20_261_103),
            ("Bookworm Books", "🎬 Entertainment", -2899, 20_261_115),
        ]
        let rows = balancesHidden ? largestFirst.sorted { $0.3 > $1.3 } : largestFirst
        let format = FloatingPointFormatStyle<Double>.Currency(code: "USD").locale(Locale(identifier: "en_US"))
        return LargestTransactionsEntry(
            date: .now.addingTimeInterval(-300),
            balancesHidden: balancesHidden,
            transactions: rows.cycled(to: count).enumerated().map { index, row in
                WidgetTransaction(
                    id: "preview-\(index)",
                    payeeName: row.0,
                    // Mirrors the snapshot, which blanks a hidden category's name; the masked preview stands in one.
                    categoryName: balancesHidden && index == 0 ? nil : row.1,
                    amount: balancesHidden ? 0 : row.2,
                    formattedAmount: balancesHidden ? mask : (Double(row.2) / 100).formatted(format),
                    date: row.3
                )
            },
            hasSnapshot: true,
            formattedTotalSpending: balancesHidden ? mask : "$1,842.00"
        )
    }
}

#Preview("Largest Transactions Small", as: .systemSmall) {
    ActualiWidget()
} timeline: {
    ActualiEntry(.largestTransactions(.previewSample(count: 1)))
    ActualiEntry(.largestTransactions(.previewSample(count: 1, balancesHidden: true)))
    ActualiEntry(.largestTransactions(LargestTransactionsEntry(date: .now, balancesHidden: false, transactions: [], hasSnapshot: true)))
    ActualiEntry(.largestTransactions(LargestTransactionsEntry(date: .now, balancesHidden: false, transactions: [], hasSnapshot: false)))
}

#Preview("Largest Transactions Medium", as: .systemMedium) {
    ActualiWidget()
} timeline: {
    ActualiEntry(.largestTransactions(.previewSample(count: 3)))
    ActualiEntry(.largestTransactions(.previewSample(count: 1)))
    ActualiEntry(.largestTransactions(.previewSample(count: 3, balancesHidden: true)))
    ActualiEntry(.largestTransactions(LargestTransactionsEntry(date: .now, balancesHidden: false, transactions: [], hasSnapshot: true)))
}

#Preview("Largest Transactions Large", as: .systemLarge) {
    ActualiWidget()
} timeline: {
    ActualiEntry(.largestTransactions(.previewSample(count: WidgetRowLimits.fitted)))
    ActualiEntry(.largestTransactions(.previewSample(count: 2)))
    ActualiEntry(.largestTransactions(.previewSample(count: WidgetRowLimits.fitted, balancesHidden: true)))
    ActualiEntry(.largestTransactions(LargestTransactionsEntry(date: .now, balancesHidden: false, transactions: [], hasSnapshot: true)))
    ActualiEntry(.largestTransactions(LargestTransactionsEntry(date: .now, balancesHidden: false, transactions: [], hasSnapshot: false)))
}

#Preview("Largest Transactions Extra Large Portrait", as: .previewExtraLargePortrait) {
    ActualiWidget()
} timeline: {
    ActualiEntry(.largestTransactions(.previewSample(count: WidgetRowLimits.fitted)))
    ActualiEntry(.largestTransactions(.previewSample(count: 3)))
    ActualiEntry(.largestTransactions(.previewSample(count: WidgetRowLimits.fitted, balancesHidden: true)))
    ActualiEntry(.largestTransactions(LargestTransactionsEntry(date: .now, balancesHidden: false, transactions: [], hasSnapshot: true)))
}

// MARK: - OverspentAlerts

private extension OverspentAlertsEntry {
    /// Preview-only: a long category name and a four-digit overspend, so
    /// truncation lands on the name. Hidden rows arrive in budget order,
    /// overspent or not, as the snapshot sends them.
    static func previewSample(count: Int, balancesHidden: Bool = false) -> OverspentAlertsEntry {
        let worstFirst: [(String, Int, Int)] = [
            ("🛒 Groceries & Household Supplies", 60000, -183_456),
            ("🍽️ Dining Out", 20000, -21550),
            ("🚌 Transport", 10000, -10820),
            ("🎁 Gifts", 5000, -5100),
            ("🐾 Pets", 3000, -3050),
            ("👕 Clothing", 10000, -12400),
            ("📺 Subscriptions", 2500, -2999),
            ("☕️ Coffee", 4000, -4650),
            ("💇 Haircuts", 3500, -4000),
            ("📚 Books", 2000, -2350),
            ("🎨 Hobbies", 5000, -5200),
            ("🅿️ Parking", 1500, -1600),
        ]
        let budgetOrder: [(String, Int, Int)] = [
            ("🏠 Rent", 150_000, -150_000),
            ("🛒 Groceries & Household Supplies", 60000, -183_456),
            ("💡 Utilities", 20000, -9611),
            ("🍽️ Dining Out", 20000, -21550),
            ("🚌 Transport", 10000, -10820),
            ("🎁 Gifts", 5000, -5100),
            ("🐾 Pets", 3000, -3050),
            ("👕 Clothing", 10000, -12400),
            ("📺 Subscriptions", 2500, -2999),
            ("☕️ Coffee", 4000, -4650),
            ("💇 Haircuts", 3500, -4000),
            ("📚 Books", 2000, -2350),
        ]
        let format = FloatingPointFormatStyle<Double>.Currency(code: "USD").locale(Locale(identifier: "en_US"))
        let mask = "\u{2022}\u{2022}\u{2022}\u{2022}"
        let text: (Int) -> String = { balancesHidden ? mask : (Double($0) / 100).formatted(format) }
        return OverspentAlertsEntry(
            date: .now.addingTimeInterval(-300),
            balancesHidden: balancesHidden,
            categories: (balancesHidden ? budgetOrder : worstFirst).cycled(to: count).enumerated().map { index, row in
                WidgetCategoryBalance(
                    id: "preview-\(index)",
                    name: row.0,
                    available: row.1 + row.2,
                    formattedAvailable: text(row.1 + row.2),
                    budgeted: row.1,
                    spent: balancesHidden ? 0 : row.2,
                    formattedSpent: text(-row.2),
                    formattedBudgeted: text(row.1)
                )
            },
            hasSnapshot: true
        )
    }
}

#Preview("Overspent Alerts Small", as: .systemSmall) {
    ActualiWidget()
} timeline: {
    ActualiEntry(.overspentAlerts(.previewSample(count: 5)))
    ActualiEntry(.overspentAlerts(.previewSample(count: 1)))
    ActualiEntry(.overspentAlerts(.previewSample(count: 4, balancesHidden: true)))
    ActualiEntry(.overspentAlerts(OverspentAlertsEntry(date: .now, balancesHidden: false, categories: [], hasSnapshot: true)))
    ActualiEntry(.overspentAlerts(OverspentAlertsEntry(date: .now, balancesHidden: false, categories: [], hasSnapshot: false)))
}

#Preview("Overspent Alerts Medium", as: .systemMedium) {
    ActualiWidget()
} timeline: {
    ActualiEntry(.overspentAlerts(.previewSample(count: 5)))
    ActualiEntry(.overspentAlerts(.previewSample(count: 2)))
    ActualiEntry(.overspentAlerts(.previewSample(count: 4, balancesHidden: true)))
    ActualiEntry(.overspentAlerts(OverspentAlertsEntry(date: .now, balancesHidden: false, categories: [], hasSnapshot: true)))
    ActualiEntry(.overspentAlerts(OverspentAlertsEntry(date: .now, balancesHidden: false, categories: [], hasSnapshot: false)))
}

#Preview("Overspent Alerts Large", as: .systemLarge) {
    ActualiWidget()
} timeline: {
    ActualiEntry(.overspentAlerts(.previewSample(count: WidgetRowLimits.fitted)))
    ActualiEntry(.overspentAlerts(.previewSample(count: 3)))
    ActualiEntry(.overspentAlerts(.previewSample(count: WidgetRowLimits.fitted, balancesHidden: true)))
    ActualiEntry(.overspentAlerts(OverspentAlertsEntry(date: .now, balancesHidden: false, categories: [], hasSnapshot: true)))
    ActualiEntry(.overspentAlerts(OverspentAlertsEntry(date: .now, balancesHidden: false, categories: [], hasSnapshot: false)))
}

#Preview("Overspent Alerts Extra Large Portrait", as: .previewExtraLargePortrait) {
    ActualiWidget()
} timeline: {
    ActualiEntry(.overspentAlerts(.previewSample(count: WidgetRowLimits.fitted)))
    ActualiEntry(.overspentAlerts(.previewSample(count: 3)))
    ActualiEntry(.overspentAlerts(.previewSample(count: WidgetRowLimits.fitted, balancesHidden: true)))
    ActualiEntry(.overspentAlerts(OverspentAlertsEntry(date: .now, balancesHidden: false, categories: [], hasSnapshot: true)))
}

// MARK: - Overview

private extension OverviewEntry {
    /// Preview-only: the sample with every section filled, masked the way
    /// the app writes it when hidden. Both variants share one date, since the
    /// preview timeline orders entries by date.
    ///
    /// `accountIds` is the edit sheet's Accounts choice, run through the
    /// provider's own filter over every sample account; empty is the default.
    static func previewSample(balancesHidden: Bool = false, accountIds: [String] = []) -> OverviewEntry {
        let sample = OverviewEntry.sample
        let snapshot = WidgetSnapshot(
            month: "", generatedAt: .now, balancesHidden: false, categories: [],
            accounts: AccountBalanceEntry.sample.accounts
        )
        let mask = { (text: String?) in balancesHidden ? "\u{2022}\u{2022}\u{2022}\u{2022}" : text }
        return OverviewEntry(
            date: .now.addingTimeInterval(-300),
            balancesHidden: balancesHidden,
            netWorth: sample.netWorth,
            formattedNetWorth: mask(sample.formattedNetWorth),
            toBudget: sample.toBudget,
            formattedToBudget: mask(sample.formattedToBudget),
            formattedTotalSpending: mask(sample.formattedTotalSpending),
            formattedTotalBudgeted: mask(sample.formattedTotalBudgeted),
            spentFraction: balancesHidden ? 0 : sample.spentFraction,
            isOverbudget: false,
            accounts: snapshot.accounts(matching: accountIds, limit: WidgetRowLimits.overview.accounts).map {
                WidgetAccountBalance(
                    id: $0.id, name: $0.name, balance: $0.balance, formattedBalance: mask($0.formattedBalance) ?? "",
                    type: $0.type, offBudget: $0.offBudget
                )
            },
            categories: sample.categories.map {
                // Hidden balances carry no bars, as the app writes them.
                WidgetCategoryBalance(
                    id: $0.id, name: $0.name, available: $0.available, formattedAvailable: mask($0.formattedAvailable) ?? "",
                    progress: balancesHidden ? nil : $0.progress
                )
            },
            transactions: sample.transactions.map {
                WidgetTransaction(
                    id: $0.id, payeeName: $0.payeeName, categoryName: $0.categoryName,
                    amount: balancesHidden ? 0 : $0.amount, formattedAmount: mask($0.formattedAmount) ?? "", date: $0.date
                )
            },
            bills: sample.bills.map {
                WidgetBillItem(
                    id: $0.id, title: $0.title, amount: $0.amount, formattedAmount: mask($0.formattedAmount) ?? "",
                    dueDay: $0.dueDay, dueMonth: $0.dueMonth, dueYear: $0.dueYear, status: $0.status
                )
            },
            hasSnapshot: true,
            barStyle: sample.barStyle
        )
    }
}

#if canImport(WidgetKit, _version: 749)
@available(iOS 27.0, *)
#Preview("Extra Large Portrait", as: .previewExtraLargePortrait) {
    OverviewWidget()
} timeline: {
    OverviewEntry.previewSample()
    OverviewEntry.previewSample(balancesHidden: true)
    OverviewEntry.empty
}

// The Accounts choice: none (the default), two, and more than the three
// rows the section holds.
@available(iOS 27.0, *)
#Preview("Extra Large Portrait, chosen accounts", as: .previewExtraLargePortrait) {
    OverviewWidget()
} timeline: {
    OverviewEntry.previewSample()
    OverviewEntry.previewSample(accountIds: ["savings", "invest"])
    OverviewEntry.previewSample(accountIds: ["invest", "credit", "savings", "checking"])
}
#endif
