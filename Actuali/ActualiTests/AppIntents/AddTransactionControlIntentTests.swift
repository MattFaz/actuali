import Foundation
import Testing
@testable import Actuali

@MainActor
struct AddTransactionControlIntentTests {
    @Test func controlIntentPostsTheAddTransactionRequest() async throws {
        #expect(AddTransactionControlIntent().target == .addTransaction)

        try await confirmation("The control intent requests the add-transaction route") { received in
            let observer = NotificationCenter.default.addObserver(
                forName: .actualiAddTransactionControl,
                object: nil,
                queue: nil
            ) { _ in
                received()
            }
            defer {
                NotificationCenter.default.removeObserver(observer)
            }

            _ = try await AddTransactionControlIntent().perform()
        }
    }
}
