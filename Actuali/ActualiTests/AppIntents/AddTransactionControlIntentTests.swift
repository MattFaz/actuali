import Foundation
import Testing
@testable import Actuali

@MainActor
struct AddTransactionControlIntentTests {
    /// `AddTransactionControlUITests` covers the app acting on the request.
    @Test func performLeavesTheRequestForTheApp() async throws {
        let key = AddTransactionControlIntent.requestedKey
        UserDefaults.standard.removeObject(forKey: key)
        defer { UserDefaults.standard.removeObject(forKey: key) }

        _ = try await AddTransactionControlIntent().perform()

        #expect(UserDefaults.standard.bool(forKey: key))
    }
}
