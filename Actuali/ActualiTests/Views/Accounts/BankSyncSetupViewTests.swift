import Foundation
import Testing
@testable import Actuali

struct BankSyncSetupViewTests {
    /// Backing out of Apple's consent sheet reports `.denied`, and FinanceKit
    /// never asks again — so the denied row must still lead somewhere (GH #555).
    @Test func deniedWalletAccessOffersSettings() {
        #expect(BankSyncSetupView.walletRow(for: .denied) == .openSettings)
    }

    @Test func otherWalletStatesKeepTheirRows() {
        #expect(BankSyncSetupView.walletRow(for: .authorized) == .accounts)
        #expect(BankSyncSetupView.walletRow(for: .notDetermined) == .connect)
        #expect(BankSyncSetupView.walletRow(for: .unsupported) == .connect)
    }

    /// Wallet data is iPhone-only and currently US-only. Offering the provider
    /// on a device where FinanceKit has nothing would open a connect button
    /// that cannot work — and that calls `FinanceStore` directly, which traps
    /// in an unsigned simulator build.
    @Test func walletProviderHiddenWhereWalletIsUnavailable() {
        #expect(!BankSyncSetupView.showsWalletRow(for: .unsupported))
        #expect(BankSyncSetupView.showsWalletRow(for: .notDetermined))
        #expect(BankSyncSetupView.showsWalletRow(for: .denied))
        #expect(BankSyncSetupView.showsWalletRow(for: .authorized))
    }

    // MARK: - Automatic sync interval (upstream's `bankSyncInterval.test.ts`)

    private func parts(_ minutes: Int, held: BankSyncSetupView.IntervalUnit? = nil) -> String {
        let parts = BankSyncSetupView.intervalParts(minutes: minutes, unit: held)
        return "\(parts.value) \(parts.unit)"
    }

    @Test func intervalPartsUseTheLargestUnitThatDividesEvenly() {
        #expect(parts(30) == "30 minute")
        #expect(parts(60) == "1 hour")
        #expect(parts(360) == "6 hour")
        #expect(parts(1440) == "1 day")
        #expect(parts(4320) == "3 day")
        #expect(parts(10080) == "1 week")
        #expect(parts(20160) == "2 week")
        // A larger unit that doesn't divide steps down, as far as minutes.
        #expect(parts(10140) == "169 hour")
        #expect(parts(1500) == "25 hour")
        #expect(parts(90) == "90 minute")
        #expect(parts(1450) == "1450 minute")
    }

    @Test func intervalPartsStartAtOneHourForAnythingThatIsntAnInterval() {
        #expect(parts(0) == "1 hour")
        #expect(parts(-5) == "1 hour")
    }

    /// The stepper holds its unit, so 60 minutes stays 60 minutes rather than
    /// turning into 1 hour under someone's finger.
    @Test func intervalPartsKeepAHeldUnitThatDivides() {
        #expect(parts(60, held: .minute) == "60 minute")
        #expect(parts(1440, held: .hour) == "24 hour")
        #expect(parts(10080, held: .day) == "7 day")
        #expect(parts(90, held: .hour) == "90 minute")
        #expect(parts(0, held: .day) == "1 hour")
    }

    @Test func steppingUpInMinutesPassesTheHourOneMinuteAtATime() {
        var minutes = 58
        var seen: [Int] = []
        for _ in 0..<3 {
            let parts = BankSyncSetupView.intervalParts(minutes: minutes, unit: .minute)
            minutes = BankSyncSetupView.intervalMinutes(value: parts.value + 1, unit: parts.unit)
            seen.append(minutes)
        }
        #expect(seen == [59, 60, 61])
    }

    @Test func intervalMinutesConvertEachUnit() {
        #expect(BankSyncSetupView.intervalMinutes(value: 30, unit: .minute) == 30)
        #expect(BankSyncSetupView.intervalMinutes(value: 6, unit: .hour) == 360)
        #expect(BankSyncSetupView.intervalMinutes(value: 2, unit: .day) == 2880)
        #expect(BankSyncSetupView.intervalMinutes(value: 3, unit: .week) == 30240)
        // Less than one of the unit counts as one.
        #expect(BankSyncSetupView.intervalMinutes(value: 0, unit: .day) == 1440)
    }

    /// Banks rate-limit refreshes, so upstream never stores less than 15 minutes.
    @Test func intervalMinutesNeverGoBelowTheFloor() {
        #expect(BankSyncSetupView.intervalMinutes(value: 1, unit: .minute) == 15)
        #expect(BankSyncSetupView.intervalMinutes(value: 14, unit: .minute) == 15)
        #expect(BankSyncSetupView.intervalMinutes(value: -3, unit: .minute) == 15)
        #expect(BankSyncSetupView.intervalMinutes(value: 15, unit: .minute) == 15)
    }

    @Test func intervalPartsRoundTrip() {
        for minutes in [15, 30, 60, 90, 360, 1440, 1450, 4320, 10080, 20160] {
            let parts = BankSyncSetupView.intervalParts(minutes: minutes)
            #expect(BankSyncSetupView.intervalMinutes(value: parts.value, unit: parts.unit) == minutes)
        }
    }

    // MARK: - BankAccountLinkView.linkableAccounts

    private func account(_ id: String, closed: Bool = false) -> Account {
        Account(id: id, name: id, type: .checking, offBudget: false, closed: closed, sortOrder: 0, balance: 0)
    }

    private func link(_ id: String, source: String, status: String? = "ok") -> BankSyncAccount {
        BankSyncAccount(
            id: id, name: id, externalAccountId: "ext-\(id)", syncSource: source,
            offBudget: false, closed: false, lastSync: Date(), status: status
        )
    }

    @Test func simpleFINRemoteKeepsTheOneFeedPerAccountRule() {
        let result = BankAccountLinkView.linkableAccounts(
            accounts: [account("free"), account("closed", closed: true), account("sf"), account("eb")],
            linked: [link("sf", source: "simpleFin"), link("eb", source: "enableBanking")],
            remoteSource: .simpleFin
        )
        #expect(result.map(\.id) == ["free"])
    }

    @Test func enableBankingRemoteListsStaleLinksThenFreeAccountsThenHealthyLinks() {
        let result = BankAccountLinkView.linkableAccounts(
            accounts: [account("free"), account("ok"), account("stale"), account("sf"), account("closed", closed: true)],
            linked: [
                link("ok", source: "enableBanking"),
                link("stale", source: "enableBanking", status: "reauth-required"),
                link("sf", source: "simpleFin"),
            ],
            remoteSource: .enableBanking
        )
        #expect(result.map(\.id) == ["stale", "free", "ok"])
    }

    @Test func onlyEnableBankingLinksAreMarkedAsReplaced() {
        let ids = BankAccountLinkView.replaceableLinkedIds([
            link("ok", source: "enableBanking"),
            link("stale", source: "enableBanking", status: "reauth-required"),
            link("sf", source: "simpleFin"),
        ], for: .enableBanking)
        #expect(ids == ["ok", "stale"])
    }

    /// A stale Wallet link keeps the "ok" of its last good sync, because a
    /// missing Wallet account is never stamped into the synced status.
    @Test func financeKitRemoteOffersOnlyStaleWalletLinksAndListsThemFirst() {
        let accounts = [
            account("free"),
            account("wallet-ok"),
            account("wallet-stale"),
            account("sf"),
            account("eb"),
            account("wallet-closed", closed: true),
        ]
        let linked = [
            link("wallet-ok", source: "financeKit"),
            link("wallet-stale", source: "financeKit"),
            link("sf", source: "simpleFin"),
            link("eb", source: "enableBanking"),
            link("wallet-closed", source: "financeKit"),
        ]
        func offered(stale: Set<String>) -> [String] {
            BankAccountLinkView.linkableAccounts(
                accounts: accounts, linked: linked, remoteSource: .financeKit, staleWalletLinkIds: stale
            ).map(\.id)
        }
        #expect(offered(stale: ["wallet-stale", "wallet-closed"]) == ["wallet-stale", "free"])
        #expect(offered(stale: []) == ["free"])
    }

    @Test func staleWalletLinksReturnsOnlyMissingFinanceKitAccounts() {
        let linked = [
            BankSyncAccount(
                id: "cash", name: "Apple Cash", externalAccountId: "old-uuid",
                syncSource: "financeKit", offBudget: false, closed: false
            ),
            BankSyncAccount(
                id: "card", name: "Apple Card", externalAccountId: "current-uuid",
                syncSource: "financeKit", offBudget: false, closed: false
            ),
            BankSyncAccount(
                id: "checking", name: "Checking", externalAccountId: "sf-uuid",
                syncSource: "simpleFin", offBudget: false, closed: false
            ),
        ]
        let available = [
            AppleWalletAccount(
                id: "current-uuid", name: "Apple Card", institutionName: "Apple", balanceCents: -1000
            ),
            AppleWalletAccount(
                id: "new-cash-uuid", name: "Apple Cash", institutionName: "Apple", balanceCents: 5000
            ),
        ]
        let stale = AppleWalletSyncView.staleWalletLinks(linked: linked, walletAccounts: available)
        #expect(stale.map(\.id) == ["cash"])
    }
}
