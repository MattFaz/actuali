import SwiftUI

enum BudgetCategoryFilter: String, CaseIterable, Identifiable {
    case all
    case overspent
    case unassigned
    case approachingLimit
    case onTrack

    var id: Self {
        self
    }

    /// Matches at the displayed precision, so a filter agrees with the rows it lists.
    func includes(_ category: CategoryBudget, hidingDecimalPlaces: Bool = false) -> Bool {
        let state = category.progressState(hidingDecimalPlaces: hidingDecimalPlaces)
        return switch self {
        case .all:
            true
        case .overspent:
            state == .overspent
        case .unassigned:
            state == .unassigned
        case .approachingLimit:
            state == .spending && category.isApproachingLimit
        case .onTrack:
            state == .funded || state == .spending
        }
    }
}
