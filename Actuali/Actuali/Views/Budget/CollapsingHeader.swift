import SwiftUI

/// How far the Budget header has folded up under the month. It follows the scroll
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
    /// What there is to fold, at full height.
    var heights: [Part: CGFloat] = [:] {
        didSet { recompute() }
    }

    @ObservationIgnored private var offset: CGFloat = 0
    @ObservationIgnored private var range = CGFloat.infinity
    private(set) var staysOpen = false

    /// How much shorter the header gets.
    var distance: CGFloat {
        heights.values.reduce(0, +)
    }

    /// How far down letting go snaps the header open or closed: nowhere while
    /// it stays open. The table would jump for nothing, and the last row of a
    /// short one could never be reached.
    var snapDistance: CGFloat {
        staysOpen ? 0 : distance
    }

    /// The table is `offset` from its top and can scroll as far as `range`.
    func scroll(to offset: CGFloat, of range: CGFloat) {
        self.offset = offset
        self.range = range
        recompute()
    }

    /// How much of `part` is folded away.
    func folded(_ part: Part) -> CGFloat {
        let above = Part.allCases.prefix(part.rawValue).reduce(0) { $0 + heights[$1, default: 0] }
        return min(max(scrolled - above, 0), heights[part, default: 0])
    }

    private func recompute() {
        // A table too short to fold all of it would leave a part half folded.
        // So would one that was, and grows while it is part way down.
        let stays = range < distance || (staysOpen && offset > 1)
        if stays != staysOpen {
            staysOpen = stays
        }
        let new = staysOpen ? 0 : min(max(offset, 0), distance)
        // Only while it folds: past that, scrolling shouldn't redraw the header.
        guard new != scrolled else { return }
        if staysOpen {
            // Rows went away: it opens on its own, not with a scroll.
            withAnimation(AppAnimation.disclosure) { scrolled = new }
        } else {
            scrolled = new
        }
    }
}

/// A table under a header that folds up as it scrolls. A hidden copy of the
/// header at full height holds its place, so scrolling never changes the
/// table's inset: if it did, the table would move under the finger.
struct CollapsingHeader<Header: View, Table: View>: View {
    let collapse: HeaderCollapse
    let background: Color
    /// Behind a glass summary the rows fade out, so they don't come back between
    /// it and the month. Otherwise the background is solid: for the bare group
    /// name before iOS 26 (GH #1040), and while reordering or without a summary.
    let fadesRows: Bool
    /// Filters in use stay between the month and the summary, as all of a header
    /// that stays open does. Even faint rows would be in the way in the gaps there.
    let hidesRowsAboveSummary: Bool
    /// Without a collapse for the hidden copy, which stays as it is.
    @ViewBuilder let header: (HeaderCollapse?) -> Header
    /// Its scroll view says so with `foldsHeader(_:)`.
    @ViewBuilder let table: Table

    var body: some View {
        table
            .softTopScrollEdgeEffect()
            // Not a `pinnedBar`: its scroll edge effect reaches down to where the
            // header ends at full height, over the rows below a folded one.
            .safeAreaInset(edge: .top, spacing: 0) {
                // Full width without a header too: the background still goes
                // behind the navigation bar then.
                VStack(spacing: 0) { header(nil) }
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity)
                    .hidden()
                    .overlay(alignment: .top) {
                        VStack(spacing: 0) { header(collapse) }
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity)
                            .background {
                                Group {
                                    if fadesRows {
                                        fade
                                    } else {
                                        background
                                    }
                                }
                                .ignoresSafeArea()
                            }
                            .onPreferenceChange(FoldHeights.self) { collapse.heights = $0 }
                    }
            }
    }

    /// Over the height of a one-row summary, at the bottom of the header. Not
    /// fully opaque above it: a little of the rows is what the glass has to show.
    private var fade: some View {
        GeometryReader { proxy in
            LinearGradient(
                stops: [
                    .init(
                        color: background.opacity(hidesRowsAboveSummary || collapse.staysOpen ? 1 : 0.7),
                        location: max(0, 1 - 50 / proxy.size.height)
                    ),
                    .init(color: background.opacity(0), location: 1),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        }
    }
}

private struct FoldsHeader: ViewModifier {
    let collapse: HeaderCollapse

    func body(content: Content) -> some View {
        content
            .onScrollGeometryChange(for: ScrollGeometry.self) { $0 } action: { _, geometry in
                // `containerSize` is already without the insets, so they don't
                // count again in how far the table can scroll.
                collapse.scroll(
                    to: geometry.contentOffset.y + geometry.contentInsets.top,
                    of: geometry.contentSize.height - geometry.containerSize.height
                )
            }
            .scrollTargetBehavior(HeaderCollapseSnap(distance: collapse.snapDistance))
    }
}

/// A preference, so a part that leaves takes its height along. Its own
/// `onDisappear` can come after the one that replaces it has reported.
private struct FoldHeights: PreferenceKey {
    static let defaultValue: [HeaderCollapse.Part: CGFloat] = [:]

    static func reduce(value: inout [HeaderCollapse.Part: CGFloat], nextValue: () -> [HeaderCollapse.Part: CGFloat]) {
        value.merge(nextValue()) { $1 }
    }
}

private struct FoldsAway: ViewModifier {
    let part: HeaderCollapse.Part
    let collapse: HeaderCollapse
    let isEnabled: Bool
    @State private var height: CGFloat = 0

    func body(content: Content) -> some View {
        let folded = isEnabled ? min(collapse.folded(part), height) : 0
        // Gone before the last of it slides under what is above.
        let opacity = folded > 0 ? max(0, 1 - 1.5 * folded / height) : 1
        content
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
            .opacity(opacity)
            .frame(height: folded > 0 ? height - folded : nil, alignment: .bottom)
            // A mask, not `clipped()`: Liquid Glass draws outside a plain clip.
            // Unfolded it leaves room for the shadows.
            .mask { Rectangle().padding(folded > 0 ? 0 : -20) }
            .preference(key: FoldHeights.self, value: isEnabled ? [part: height] : [:])
    }
}

extension View {
    /// The scroll view that folds the header. On that view itself, not around
    /// what may replace it: while one fades into the other, it could go on
    /// following the one that leaves.
    func foldsHeader(_ collapse: HeaderCollapse) -> some View {
        modifier(FoldsHeader(collapse: collapse))
    }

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

    /// Unlike a content offset, the target's rect is 0 at the top of the table,
    /// whatever the insets.
    func updateTarget(_ target: inout ScrollTarget, context _: TargetContext) {
        target.rect.origin.y = Self.resting(target.rect.minY, distance: distance)
    }

    /// Where a scroll that would end at `y` ends instead.
    nonisolated static func resting(_ y: CGFloat, distance: CGFloat) -> CGFloat {
        guard y > 0, y < distance else { return y }
        return y < distance / 2 ? 0 : distance
    }
}
