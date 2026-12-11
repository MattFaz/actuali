import AppIntents

/// Overview's own settings, so its Accounts choice never reaches Category
/// Balances. Overview used SelectCategoriesIntent before this existed;
/// WidgetKit keys saved settings to the intent type, so Overview widgets
/// added before the switch fall back to the automatic categories once.
struct OverviewConfigurationIntent: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Overview"
    static let description = IntentDescription("Net worth, budget, accounts, categories, transactions, and bills at a glance.")

    /// Declared above Categories so the edit sheet follows the widget's
    /// section order. nil / empty falls back to the on-budget accounts,
    /// as in Account Balances.
    @Parameter(title: "Accounts")
    var accounts: [WidgetAccountEntity]?

    /// nil / empty falls back to the budget's first categories.
    @Parameter(title: "Categories")
    var categories: [WidgetCategoryEntity]?

    /// Each category's Budget tab progress bar under its row, as in
    /// SelectCategoriesIntent. The app's own Budget Progress Bars setting
    /// doesn't affect it; that one is for the Budget tab.
    @Parameter(title: "Budget Progress Bars", default: true)
    var showsProgressBars: Bool
}
