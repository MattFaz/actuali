import SwiftUI
import Testing
@testable import Actuali

/// Which group header the top bar shows, and how far the next one has pushed
/// it out, from where each header sits on screen.
@MainActor
struct StickyGroupTrackerTests {
    private func tracker(barBottom: CGFloat = 200, headerHeight: CGFloat = 44) -> StickyGroupTracker {
        let tracker = StickyGroupTracker()
        tracker.order = ["a", "b", "c"]
        tracker.barBottom = barBottom
        tracker.headerHeight = headerHeight
        return tracker
    }

    @Test func firstGroupIsCurrentBeforeAnythingScrolls() {
        let tracker = tracker()
        tracker.setTop(300, for: "b")
        #expect(tracker.state == .init(current: "a"))
    }

    @Test func nextGroupPushesTheCurrentOneOutAsItArrives() {
        let tracker = tracker()
        tracker.setTop(180, for: "b") // 20 pt past the bar's bottom edge
        #expect(tracker.state == .init(current: "a", next: "b", push: 20))
    }

    @Test func groupAttachesOnceItHasRisenAHeaderHeightAboveTheBar() {
        let tracker = tracker()
        tracker.setTop(156, for: "b")
        #expect(tracker.state == .init(current: "b"))
    }

    @Test func groupAboveTheBarStaysCurrentWhileTheNextWaits() {
        let tracker = tracker()
        tracker.setTop(100, for: "b")
        tracker.setTop(260, for: "c")
        #expect(tracker.state == .init(current: "b"))
    }

    @Test func resetForgetsScrolledPastGroupsAtTheTop() {
        let tracker = tracker()
        tracker.setTop(100, for: "b")
        tracker.reset()
        #expect(tracker.state == .init(current: "a"))
    }

    @Test func losingTheCurrentGroupFallsBackWithoutAScroll() {
        let tracker = tracker()
        tracker.setTop(100, for: "b")
        tracker.order = ["a", "c"]
        #expect(tracker.state == .init(current: "a"))
        // Back again, it has to be measured afresh.
        tracker.order = ["a", "b", "c"]
        #expect(tracker.state == .init(current: "a"))
    }

    @Test func noGroupsLeavesNothingInTheBar() {
        let tracker = tracker()
        tracker.setTop(100, for: "b")
        tracker.order = []
        #expect(tracker.state == .init())
    }

    @Test func barGrowingOverAHeaderPushesWithoutAScroll() {
        let tracker = tracker()
        tracker.setTop(210, for: "b")
        #expect(tracker.state == .init(current: "a"))
        tracker.barBottom = 220
        #expect(tracker.state == .init(current: "a", next: "b", push: 10))
    }
}
