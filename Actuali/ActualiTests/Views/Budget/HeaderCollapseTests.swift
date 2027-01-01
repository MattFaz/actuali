import CoreGraphics
import Testing
@testable import Actuali

@MainActor
struct HeaderCollapseTests {
    private func collapse(filters: CGFloat = 60, uncategorized: CGFloat = 50, totals: CGFloat = 40) -> HeaderCollapse {
        let collapse = HeaderCollapse()
        collapse.setHeight(filters, of: .filters)
        collapse.setHeight(uncategorized, of: .uncategorized)
        collapse.setHeight(totals, of: .totals)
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
        collapse.setOffset(offset)
        #expect(folded(collapse) == expected)
        #expect(expected.reduce(0, +) == collapse.scrolled)
    }

    @Test("Pulling to refresh doesn't stretch the header")
    func overscroll() {
        let collapse = collapse()
        collapse.setOffset(-80)
        #expect(collapse.scrolled == 0)
    }

    @Test("A filter in use keeps its row, and the rest still folds")
    func filterInUse() {
        let collapse = collapse()
        collapse.setOffset(900)
        collapse.setHeight(0, of: .filters)
        #expect(collapse.distance == 90)
        #expect(folded(collapse) == [0, 50, 40])
    }

    @Test("A row that appears while scrolled down is folded from the start")
    func rowAppearsWhileFolded() {
        let collapse = collapse(uncategorized: 0)
        collapse.setOffset(900)
        #expect(collapse.scrolled == 100)
        collapse.setHeight(50, of: .uncategorized)
        #expect(folded(collapse) == [60, 50, 40])
    }

    @Test("Letting go halfway opens or closes the header, whichever is nearer", arguments: [
        (-30, -30), (0, 0), (40, 0), (74, 0), (75, 150), (149, 150), (150, 150), (400, 400),
    ] as [(CGFloat, CGFloat)])
    func snaps(y: CGFloat, expected: CGFloat) {
        #expect(HeaderCollapseSnap.resting(y, distance: 150, range: 800) == expected)
    }

    @Test("A short table stays where it was let go, so its last row can be reached")
    func shortTable() {
        #expect(HeaderCollapseSnap.resting(50, distance: 150, range: 50) == 50)
    }
}
