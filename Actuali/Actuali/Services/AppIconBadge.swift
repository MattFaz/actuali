import Foundation
import os
import UserNotifications

private let badgeLog = Logger(subsystem: "com.mfazz.Actuali", category: "AppIconBadge")

/// Seam over UNUserNotificationCenter so the badge's opt-in gating is testable.
protocol BadgeCountSetting: Sendable {
    @concurrent
    func setBadgeCount(_ count: Int) async throws
}

extension UNUserNotificationCenter: BadgeCountSetting {}

/// Mirrors the uncategorized-transaction count onto the app icon (GH #781).
/// Opt-in from Settings > Notifications, default off.
enum AppIconBadge {
    static let key = "appIconBadgeEnabled"

    static func isEnabled(defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: key)
    }

    /// Called on every count change. A no-op while the badge is off, so users
    /// who never opted in see no badge writes; turning it off clears via `set(0)`.
    static func update(count: Int, defaults: UserDefaults = .standard,
                       center: any BadgeCountSetting = UNUserNotificationCenter.current()) async {
        guard isEnabled(defaults: defaults) else { return }
        await set(count, center: center)
    }

    static func set(_ count: Int, center: any BadgeCountSetting = UNUserNotificationCenter.current()) async {
        do {
            try await center.setBadgeCount(count)
        } catch {
            badgeLog.error("Failed to set app icon badge: \(error.localizedDescription, privacy: .public)")
        }
    }
}
