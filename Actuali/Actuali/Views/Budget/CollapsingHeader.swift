import SwiftUI

/// How far Clean's header has folded up under the month. It follows the scroll
/// point for point, so the table stays against its bottom edge until it is at
/// its smallest, and only then passes under it.
@MainActor
@Observable
final class HeaderCollapse {
    /// What folds away, in the order it does.
    enum Part: Int, CaseIterable {
        case filters, uncategorized, totals
    }

    private(set) var scrolled: CGFloat = 0
    private var heights: [Part: CGFloat] = [:]
    @ObservationIgnored private var offset: CGFloat = 0

    /// How much shorter the header gets.
    var distance: CGFloat {
        heights.values.reduce(0, +)
    }

    /// How far the table has scrolled from its top.
    func setOffset(_ y: CGFloat) {
        offset = y
        recompute()
    }

    func setHeight(_ height: CGFloat, of part: Part) {
        guard heights[part, default: 0] != height else { return }
        heights[part] = height
        recompute()
    }

    /// How much of `part` is folded away.
    func folded(_ part: Part) -> CGFloat {
        let above = Part.allCases.prefix(part.rawValue).reduce(0) { $0 + heights[$1, default: 0] }
        return min(max(scrolled - above, 0), heights[part, default: 0])
    }

    private func recompute() {
        let new = min(max(offset, 0), distance)
        // Only while it folds: past that, scrolling shouldn't redraw the header.
        if new != scrolled {
            scrolled = new
        }
    }
}

/// A header over a table that folds up as the table scrolls. A hidden copy at
/// full height holds its place, so the table's inset never changes: if it did,
/// the table would move under the finger.
struct CollapsingHeader<Content: View>: View {
    /// Nil for a header that stays as it is.
    let collapse: HeaderCollapse?
    /// Solid, so the rows don't show through the group name (GH #1040).
    let background: Color
    @ViewBuilder let content: (HeaderCollapse?) -> Content

    var body: some View {
        if let collapse {
            VStack(spacing: 0) { content(nil) }
                .hidden()
                .overlay(alignment: .top) {
                    VStack(spacing: 0) { content(collapse) }
                        .fixedSize(horizontal: false, vertical: true)
                        .background(background)
                }
        } else {
            VStack(spacing: 0) { content(nil) }
                .background(background)
        }
    }
}

private struct FoldsAway: ViewModifier {
    let part: HeaderCollapse.Part
    let collapse: HeaderCollapse
    let isEnabled: Bool
    @State private var height: CGFloat = 0

    func body(content: Content) -> some View {
        let folded = isEnabled ? collapse.folded(part) : 0
        content
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
            // Gone before the last of it slides under what is above.
            .opacity(folded > 0 ? max(0, 1 - 1.5 * folded / height) : 1)
            .frame(height: folded > 0 ? height - folded : nil, alignment: .bottom)
            // A mask, not `clipped()`: Liquid Glass draws outside a plain clip.
            // Unfolded it leaves room for the shadows.
            .mask { Rectangle().padding(folded > 0 ? 0 : -20) }
            .accessibilityHidden(folded > 0 && folded >= height)
            .onChange(of: isEnabled ? height : 0, initial: true) { _, height in
                collapse.setHeight(height, of: part)
            }
            .onDisappear { collapse.setHeight(0, of: part) }
    }
}

extension View {
    /// Folds up from the top when it is `part`'s turn.
    @ViewBuilder
    func foldsAway(_ part: HeaderCollapse.Part, in collapse: HeaderCollapse?, isEnabled: Bool = true) -> some View {
        if let collapse {
            modifier(FoldsAway(part: part, collapse: collapse, isEnabled: isEnabled))
        } else {
            self
        }
    }
}

/// Doesn't leave the header half folded.
struct HeaderCollapseSnap: ScrollTargetBehavior {
    let distance: CGFloat

    func updateTarget(_ target: inout ScrollTarget, context: TargetContext) {
        target.rect.origin.y = Self.resting(
            target.rect.minY,
            distance: distance,
            range: context.contentSize.height - context.containerSize.height
        )
    }

    /// Where a scroll that would end at `y` ends instead. A table too short to
    /// fold the header fully stays where it was let go, or its last row could
    /// never be reached.
    nonisolated static func resting(_ y: CGFloat, distance: CGFloat, range: CGFloat) -> CGFloat {
        guard y > 0, y < distance, range >= distance else { return y }
        return y < distance / 2 ? 0 : distance
    }
}
