import Foundation

/// Durable one-shot handoff from the Control Center intent to the app.
enum AddTransactionControlRequest {
    static let pendingKey = "com.mfazz.ActualiOS.add-transaction-control.pending"
    static let sharedDefaults = WidgetSnapshotStore.appGroupID.flatMap(UserDefaults.init(suiteName:))

    static func markPending() {
        guard let sharedDefaults else { return }
        markPending(in: sharedDefaults)
    }

    static func markPending(in defaults: UserDefaults) {
        defaults.set(true, forKey: pendingKey)
    }

    static func consumePending() -> Bool {
        guard let sharedDefaults else { return false }
        return consumePending(from: sharedDefaults)
    }

    static func consumePending(from defaults: UserDefaults) -> Bool {
        guard defaults.bool(forKey: pendingKey) else { return false }
        defaults.removeObject(forKey: pendingKey)
        return true
    }
}
