import Foundation
import SwiftUI
import UIKit

/// Where a category stands this month (CategoryBudget.progressState). Shared
/// so the widgets can color each category by its status, as the app does.
enum CategoryProgressState: String, CaseIterable, Hashable, Codable {
    case unassigned
    case funded
    case spending
    case spent
    case overspent
}

extension CategoryProgressState {
    /// The status color until the user picks their own.
    var tint: Color {
        switch self {
        case .overspent: .red
        case .spent: .orange
        case .spending: .blue
        case .funded: .green
        case .unassigned: .secondary
        }
    }

    /// The color the user picked for this status, or its system tint.
    func color(custom: CategoryStatusDotColorComponents?) -> Color {
        custom?.color ?? tint
    }
}

extension CategoryStatusDotColorComponents {
    var color: Color {
        Color(.sRGB, red: red, green: green, blue: blue, opacity: alpha)
    }
}

extension CategoryBalanceColor {
    var color: Color {
        switch self {
        case .red: .red
        case .orange: .orange
        case .green: .green
        case .secondary: .secondary
        }
    }
}

extension WidgetCategoryBalance {
    /// The Budget tab's color for the amount. Neutral when balances are
    /// hidden so the mask doesn't leak the sign. Placeholders and snapshots
    /// from before the app sent the color fall back to red when overspent,
    /// green otherwise.
    func availableColor(hidden: Bool) -> Color {
        if hidden {
            return .primary
        }
        return amountColor?.color ?? (isOverspent ? .red : .green)
    }
}

/// The Budget tab's progress bar drawing, shared so the Category Balances
/// widget draws exactly the same bar.
struct CategoryProgressTrack: View {
    static let height: CGFloat = 5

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
        .frame(height: Self.height)
    }
}
