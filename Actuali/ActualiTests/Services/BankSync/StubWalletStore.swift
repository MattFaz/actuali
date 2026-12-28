import Foundation
import Synchronization
@testable import Actuali

/// A canned Wallet, standing in for FinanceKit off-device. Shared by the
/// wallet-sync suites and the mixed-source tests in
/// `BudgetStoreBankSyncTests`.
struct StubWalletStore: AppleWalletReading {
    struct ReadFailed: Error {}

    /// Background delivery requests, in order. A class so a copy of the stub
    /// handed to the store still reports into the test's instance.
    final class DeliveryLog: Sendable {
        let requests = Mutex<[Bool]>([])
    }

    var beforeAvailability: (@Sendable () async -> Void)?
    var availabilityValue: AppleWalletAvailability = .authorized
    var accountsValue: [AppleWalletAccount] = []
    var transactionsByAccount: [String: [AppleWalletTransaction]] = [:]
    /// When set, `accounts()` throws — a Wallet read gone wrong.
    var throwsOnAccounts = false
    /// What `setBackgroundDelivery` reports; false mimics a pre-iOS 26 device.
    var backgroundDeliverySupported = true
    let deliveryLog = DeliveryLog()

    func availability() async -> AppleWalletAvailability {
        await beforeAvailability?()
        return availabilityValue
    }

    func requestAccess() async throws -> Bool {
        availabilityValue == .authorized
    }

    func accounts() async throws -> [AppleWalletAccount] {
        if throwsOnAccounts {
            throw ReadFailed()
        }
        return accountsValue
    }

    /// sinceDay is deliberately ignored: the provider must hold its own window
    /// filter even when a store over-serves, which these tests exercise.
    func transactions(accountId: String, sinceDay: Int) async throws -> [AppleWalletTransaction] {
        transactionsByAccount[accountId] ?? []
    }

    func setBackgroundDelivery(enabled: Bool) -> Bool {
        guard backgroundDeliverySupported else { return false }
        deliveryLog.requests.withLock { $0.append(enabled) }
        return true
    }
}

/// Counts how often a sync asks Wallet for its accounts.
final class CountingWalletStore: AppleWalletReading {
    let base: StubWalletStore
    private let calls = Mutex(0)

    init(base: StubWalletStore) {
        self.base = base
    }

    var accountCalls: Int {
        calls.withLock { $0 }
    }

    func availability() async -> AppleWalletAvailability {
        await base.availability()
    }

    func requestAccess() async throws -> Bool {
        try await base.requestAccess()
    }

    func accounts() async throws -> [AppleWalletAccount] {
        calls.withLock { $0 += 1 }
        return try await base.accounts()
    }

    func transactions(accountId: String, sinceDay: Int) async throws -> [AppleWalletTransaction] {
        try await base.transactions(accountId: accountId, sinceDay: sinceDay)
    }

    func setBackgroundDelivery(enabled: Bool) -> Bool {
        base.setBackgroundDelivery(enabled: enabled)
    }
}
