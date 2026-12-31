import Foundation
import Testing
@testable import Actuali

struct AddTransactionControlRequestTests {
    @Test func pendingRequestIsConsumedOnlyOnce() throws {
        let suiteName = "AddTransactionControlRequestTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        #expect(!AddTransactionControlRequest.consumePending(from: defaults))

        AddTransactionControlRequest.markPending(in: defaults)

        #expect(AddTransactionControlRequest.consumePending(from: defaults))
        #expect(!AddTransactionControlRequest.consumePending(from: defaults))
        #expect(defaults.object(forKey: AddTransactionControlRequest.pendingKey) == nil)
    }
}
