import AppIntents
import WidgetKit

struct SelectCategoriesIntent: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Select Categories"
    static let description = IntentDescription("Choose which category balances the widget shows.")

    /// nil / empty means "not configured yet" — the widget falls back to the
    /// budget's first categories instead of rendering blank.
    @Parameter(title: "Categories")
    var categories: [WidgetCategoryEntity]?

    /// The Budget tab's progress bar under each category. Off trades the
    /// bars for a fourth category on Medium.
    @Parameter(title: "Progress Bars", default: true)
    var showProgressBars: Bool
}

/// The Overview widget's own category picker. Its rows have no progress
/// bars, so Category Balances' switch for them has no place in its settings.
struct SelectOverviewCategoriesIntent: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Select Categories"
    static let description = IntentDescription("Choose which category balances the widget shows.")

    /// nil / empty falls back to the budget's first categories, as above.
    @Parameter(title: "Categories")
    var categories: [WidgetCategoryEntity]?
}
