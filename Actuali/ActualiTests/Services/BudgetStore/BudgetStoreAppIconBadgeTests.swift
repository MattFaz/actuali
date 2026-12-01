import Foundation
import Testing
@testable import Actuali

@MainActor
struct BudgetStoreAppIconBadgeTests {
    /// Each launch starts at 0, so a load that reads 0 must still write the
    /// badge: iOS keeps the last session's badge until the app overwrites it.
    @Test func uncategorizedCountMirrorsToBadgeEvenWhenUnchanged() async throws {
        let name = "BudgetStoreAppIconBadgeTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(true, forKey: AppIconBadge.key)
        let center = BadgeCenterSpy()
        let store = BudgetStore.previewInstance()

        try await AppIconBadge.$defaults.withValue(defaults) {
            try await AppIconBadge.$center.withValue(center) {
                store.uncategorizedCount = 0
                store.uncategorizedCount = 2
                let deadline = ContinuousClock.now.advanced(by: .seconds(10))
                while center.counts.count < 2, ContinuousClock.now < deadline {
                    try await Task.sleep(for: .milliseconds(10))
                }
            }
        }

        #expect(center.counts == [0, 2])
    }
}

private final class BadgeCenterSpy: BadgeCountSetting, @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [Int] = []
    var counts: [Int] {
        lock.withLock { recorded }
    }

    func setBadgeCount(_ count: Int) async throws {
        lock.withLock { recorded.append(count) }
    }
}
