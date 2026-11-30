import Foundation
import SwiftUI
import UIKit

/// Where a category stands this month (CategoryBudget.progressState). Shared
/// so the widgets can look up the app's color for each category's status.
enum CategoryProgressState: String, CaseIterable, Hashable, Codable {
    case unassigned
    case funded
    case spending
    case spent
    case overspent
}

/// The Budget tab's progress bar drawing, shared so the Category Balances
/// widget draws exactly the same bar.
struct CategoryProgressTrack: View {
    /// Filled share, 0...1, already inverted in inverse mode.
    let fraction: Double
    let color: Color
    let state: CategoryProgressState
    let inverted: Bool

    /// Inverse mode empties the fill as money runs out, so the status color
    /// has to live in the track or an overspent row reads as a spent one.
    private var trackTint: Color {
        inverted || state == .funded ? color.opacity(0.25) : Color(.systemFill)
    }

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(trackTint)
                Capsule()
                    .fill(color)
                    .frame(width: geometry.size.width * fraction)
            }
        }
        .frame(height: 5)
    }
}
