import Foundation
import Testing
@testable import Actuali

struct EnableBankingSyncViewTests {
    @Test func readinessFollowsServerStatus() {
        #expect(EnableBankingSyncView.readiness(for: nil) == .unavailable)
        #expect(EnableBankingSyncView.readiness(for: false) == .notConfigured)
        #expect(EnableBankingSyncView.readiness(for: true) == .ready)
    }

    @Test func failedStatusCheckIsNotReportedAsAnOutdatedServer() {
        let offline = URLError(.notConnectedToInternet)
        #expect(EnableBankingSyncView.readiness(failure: offline) == .failed(offline.localizedDescription))
        #expect(EnableBankingSyncView.readiness(failure: offline) != .unavailable)
    }

    @Test func cancelledStatusCheckLeavesTheStateAlone() {
        #expect(EnableBankingSyncView.readiness(failure: CancellationError()) == nil)
        #expect(EnableBankingSyncView.readiness(failure: URLError(.cancelled)) == nil)
    }

    @Test func aCleanSyncReportsOnOneFooterLine() {
        let result = BudgetStore.BankSyncResult(added: 2, updated: 1)
        #expect(result.summary.contains("\n\n"))
        let line = EnableBankingSyncView.cleanSummary(of: result)
        #expect(line != nil)
        #expect(line?.contains("\n") == false)
        #expect(EnableBankingSyncView.cleanSummary(of: BudgetStore.BankSyncResult()) != nil)
    }

    @Test func aSyncWithProblemsLeavesTheReportingToTheAlert() {
        let result = BudgetStore.BankSyncResult(added: 1, problems: ["Bridge said: retry later"])
        #expect(EnableBankingSyncView.cleanSummary(of: result) == nil)
    }

    /// A sync a budget change stops isn't a failure, and the screen belongs
    /// to the budget being left: no footer, no alert.
    @MainActor
    @Test func aSyncABudgetChangeStopsSaysNothing() async throws {
        let (database, url) = try await makeTestDatabase(TestSchema.core)
        defer { try? FileManager.default.removeItem(at: url) }
        let store = try await makeTestStore(database: database)
        let suite = "EnableBankingSyncViewTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        store.configureAppleWalletLinksForTesting(defaults: defaults, budgetId: "leaving")
        // As a switch leaves it until the next budget has loaded.
        await store.closeBudgetConnectionsForTesting()

        let outcome = await EnableBankingSyncView.runSync(of: [], in: store)

        #expect(outcome.summary == nil)
        #expect(outcome.alert == nil)
    }
}
