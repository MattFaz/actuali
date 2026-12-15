import SwiftUI

extension EnvironmentValues {
    /// The symbol for each category that has a target, keyed by category id.
    @Entry var targetSymbols: [String: String] = [:]
}

/// The icon beside a category's balance, as Actua draws it: a pie of how
/// much of the target is funded, a check once it is reached, else the kind of
/// target.
struct GoalBadge: Equatable {
    enum Glyph: Equatable {
        case symbol(String)
        /// A pie filled to this share, 0...1.
        case ring(Double)
    }

    let glyph: Glyph
    let label: LocalizedStringResource

    var icon: some View {
        Image(systemName: symbol)
            .accessibilityLabel(Text(label))
    }

    static func make(for category: CategoryBudget, targetSymbol: String?, isMasked: Bool = false) -> GoalBadge? {
        // Progress would show what a masked balance hides.
        if !isMasked, let progress = category.balanceGoalProgress {
            switch progress.status {
            case .goalReached:
                return GoalBadge(glyph: .symbol("checkmark.circle"), label: "Goal reached")
            case .goalOverfunded:
                return GoalBadge(glyph: .symbol("checkmark.circle"), label: "Funded past goal")
            default:
                let fraction = progress.unfinishedFraction ?? 0
                // Never reads 100% before the goal is reached.
                let percent = min(Int(fraction * 100), 99)
                return GoalBadge(glyph: .ring(fraction), label: "\(percent)% funded")
            }
        }
        if let targetSymbol {
            return GoalBadge(glyph: .symbol(targetSymbol), label: "Has a target")
        }
        return category.goal == nil ? nil : GoalBadge(glyph: .symbol("target"), label: "Has a target")
    }
}

/// A `GoalBadge` drawn at `size` points, or at the caption size.
struct GoalBadgeView: View {
    @EnvironmentObject private var budgetStore: BudgetStore
    @ScaledMetric(relativeTo: .caption) private var captionSize: CGFloat = 12
    let badge: GoalBadge
    var size: CGFloat?

    var body: some View {
        Group {
            switch badge.glyph {
            case .symbol(let name):
                Image(systemName: name)
                    .font(size.map { .system(size: $0) } ?? .caption)
            case .ring(let fraction):
                GoalRing(fraction: fraction)
                    .foregroundStyle(budgetStore.categoryStatusDotColor(for: .goalInProgress))
                    .frame(width: size ?? captionSize, height: size ?? captionSize)
            }
        }
        .accessibilityLabel(Text(badge.label))
    }
}

/// An outlined circle with a pie filled clockwise from the top.
private struct GoalRing: View {
    let fraction: Double

    var body: some View {
        ZStack {
            Circle().strokeBorder(lineWidth: 1.5)
            Pie(fraction: fraction)
        }
    }

    private struct Pie: Shape {
        let fraction: Double

        func path(in rect: CGRect) -> Path {
            var path = Path()
            let center = CGPoint(x: rect.midX, y: rect.midY)
            path.move(to: center)
            path.addArc(
                center: center, radius: min(rect.width, rect.height) / 2,
                startAngle: .degrees(-90), endAngle: .degrees(-90 + 360 * fraction), clockwise: false
            )
            path.closeSubpath()
            return path
        }
    }
}

struct GoalIcon: View {
    let category: CategoryBudget
    @EnvironmentObject private var budgetStore: BudgetStore
    @Environment(\.targetSymbols) private var targetSymbols

    var body: some View {
        if let badge = budgetStore.goalBadge(for: category, targetSymbol: targetSymbols[category.categoryId]) {
            GoalBadgeView(badge: badge)
        }
    }
}

extension BudgetStore {
    func goalBadge(for category: CategoryBudget, targetSymbol: String?) -> GoalBadge? {
        guard showGoalIcons, goalTemplatesEnabled else { return nil }
        return GoalBadge.make(for: category, targetSymbol: targetSymbol, isMasked: hideBalances)
    }
}
