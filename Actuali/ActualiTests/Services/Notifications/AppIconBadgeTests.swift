import Foundation
import Testing
@testable import Actuali

struct AppIconBadgeTests {
    private func makeDefaults() -> UserDefaults {
        let name = "AppIconBadgeTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    @Test func disabledByDefault() {
        #expect(AppIconBadge.isEnabled(defaults: makeDefaults()) == false)
    }

    /// Users who never opted in get no badge writes at all (GH #781).
    @Test func updateDoesNothingWhileDisabled() async {
        let center = BadgeCenterSpy()

        await AppIconBadge.update(count: 3, defaults: makeDefaults(), center: center)

        #expect(center.counts.isEmpty)
    }

    @Test func updateMirrorsCountWhileEnabled() async {
        let defaults = makeDefaults()
        defaults.set(true, forKey: AppIconBadge.key)
        let center = BadgeCenterSpy()

        await AppIconBadge.update(count: 3, defaults: defaults, center: center)
        await AppIconBadge.update(count: 0, defaults: defaults, center: center)

        #expect(center.counts == [3, 0])
    }
}

private final class BadgeCenterSpy: BadgeCountSetting, @unchecked Sendable {
    var counts: [Int] = []

    func setBadgeCount(_ count: Int) async throws {
        counts.append(count)
    }
}
