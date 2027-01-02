import CoreGraphics
import Testing
@testable import Actuali

@MainActor
struct HeaderCollapseTests {
    private func collapse(filters: CGFloat = 60, uncategorized: CGFloat = 50, totals: CGFloat = 40) -> HeaderCollapse {
        let collapse = HeaderCollapse()
        collapse.heights = [.filters: filters, .uncategorized: uncategorized, .totals: totals]
        return collapse
    }

    private func folded(_ collapse: HeaderCollapse) -> [CGFloat] {
        HeaderCollapse.Part.allCases.map(collapse.folded)
    }

    @Test("The parts fold one after the other, in step with the scroll", arguments: [
        (0, [0, 0, 0]),
        (20, [20, 0, 0]),
        (60, [60, 0, 0]),
        (75, [60, 15, 0]),
        (130, [60, 50, 20]),
        (150, [60, 50, 40]),
        (900, [60, 50, 40]),
    ] as [(CGFloat, [CGFloat])])
    func foldsInOrder(offset: CGFloat, expected: [CGFloat]) {
        let collapse = collapse()
        collapse.scroll(to: offset, of: 2000)
        #expect(folded(collapse) == expected)
        #expect(expected.reduce(0, +) == collapse.scrolled)
    }

    @Test("Rows pass under the header only once it is at its smallest")
    func coversRows() {
        let collapse = collapse()
        for (offset, covers) in [(-80, false), (0, false), (150, false), (160, true), (100, false)] as [(CGFloat, Bool)] {
            collapse.scroll(to: offset, of: 2000)
            #expect(collapse.coversRows == covers, "at \(offset)")
        }
        // Too short to fold: they pass under the open header right away.
        collapse.scroll(to: 20, of: 149)
        #expect(collapse.coversRows)
    }

    @Test("Pulling to refresh doesn't stretch the header")
    func overscroll() {
        let collapse = collapse()
        collapse.scroll(to: -80, of: 2000)
        #expect(collapse.scrolled == 0)
    }

    @Test("A table too short to fold it all leaves the header open")
    func shortTableStaysOpen() {
        let collapse = collapse()
        collapse.scroll(to: 100, of: 149)
        #expect(folded(collapse) == [0, 0, 0])
    }

    @Test("A table that grows while part way down keeps the header open until it is back at the top")
    func grownTable() {
        let collapse = collapse()
        collapse.scroll(to: 100, of: 149)
        collapse.scroll(to: 100, of: 2000)
        #expect(folded(collapse) == [0, 0, 0])
        #expect(HeaderCollapseSnap.resting(100, distance: collapse.snapDistance) == 100, "the table shouldn't jump")
        collapse.scroll(to: 0, of: 2000)
        collapse.scroll(to: 100, of: 2000)
        #expect(folded(collapse) == [60, 40, 0])
        #expect(HeaderCollapseSnap.resting(100, distance: collapse.snapDistance) == 150)
    }

    @Test("A filter in use keeps its row, and the rest still folds")
    func filterInUse() {
        let collapse = collapse()
        collapse.scroll(to: 900, of: 2000)
        collapse.heights[.filters] = nil
        #expect(collapse.distance == 90)
        #expect(folded(collapse) == [0, 50, 40])
    }

    @Test("A row that appears while scrolled down is folded from the start")
    func rowAppearsWhileFolded() {
        let collapse = collapse(uncategorized: 0)
        collapse.scroll(to: 900, of: 2000)
        #expect(collapse.scrolled == 100)
        collapse.heights[.uncategorized] = 50
        #expect(folded(collapse) == [60, 50, 40])
    }

    @Test("Letting go halfway opens or closes the header, whichever is nearer", arguments: [
        (-30, -30), (0, 0), (40, 0), (74, 0), (75, 150), (149, 150), (150, 150), (400, 400),
    ] as [(CGFloat, CGFloat)])
    func snaps(y: CGFloat, expected: CGFloat) {
        #expect(HeaderCollapseSnap.resting(y, distance: 150) == expected)
    }

    @Test("A short table stays where it was let go, so its last row can be reached")
    func shortTable() {
        let collapse = collapse()
        collapse.scroll(to: 50, of: 50)
        #expect(HeaderCollapseSnap.resting(50, distance: collapse.snapDistance) == 50)
    }
}
