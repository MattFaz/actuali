import Foundation

/// Where a category stands this month (CategoryBudget.progressState). Shared
/// so the widgets can look up the app's color for each category's status.
enum CategoryProgressState: String, CaseIterable, Hashable, Codable {
    case unassigned
    case funded
    case spending
    case spent
    case overspent
}
