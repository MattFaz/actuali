import AppIntents
import WidgetKit

struct SelectCategoriesIntent: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Select Categories"
    static let description = IntentDescription("Choose which category balances the widget shows.")

    /// nil / empty means "not configured yet" — the widget falls back to the
    /// budget's first categories instead of rendering blank.
    @Parameter(title: "Categories")
    var categories: [WidgetCategoryEntity]?

    /// Each category's Budget tab progress bar under its row. On for
    /// widgets set up before the option existed too. The app's own Budget
    /// Progress Bars setting doesn't affect it; that one is for the Budget
    /// tab.
    @Parameter(title: "Budget Progress Bars", default: true)
    var showsProgressBars: Bool
}
