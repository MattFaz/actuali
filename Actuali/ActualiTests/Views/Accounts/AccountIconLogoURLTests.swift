import Foundation
import Testing
import UIKit
@testable import Actuali

struct AccountIconLogoURLTests {
    @Test func parsesBareDomainAndStripsWWW() {
        let bare = AccountIconPickerSheet.faviconURL(for: "  Chase.COM ")
        #expect(bare?.absoluteString == "https://t1.gstatic.com/faviconV2?client=SOCIAL&type=FAVICON&fallback_opts=TYPE,SIZE,URL&url=http://chase.com&size=128")

        let withWWW = AccountIconPickerSheet.faviconURL(for: "www.bankofamerica.com/login")
        #expect(withWWW?.absoluteString == "https://t1.gstatic.com/faviconV2?client=SOCIAL&type=FAVICON&fallback_opts=TYPE,SIZE,URL&url=http://bankofamerica.com&size=128")
    }

    @Test func parsesFullURL() {
        let url = AccountIconPickerSheet.faviconURL(for: "https://online.citi.com/US/login.do", size: 64)
        #expect(url?.absoluteString == "https://t1.gstatic.com/faviconV2?client=SOCIAL&type=FAVICON&fallback_opts=TYPE,SIZE,URL&url=http://online.citi.com&size=64")
    }

    @Test func rejectsIncompleteOrInvalidDomains() {
        #expect(AccountIconPickerSheet.faviconURL(for: "") == nil)
        #expect(AccountIconPickerSheet.faviconURL(for: "chase") == nil)
        #expect(AccountIconPickerSheet.faviconURL(for: ".com") == nil)
        #expect(AccountIconPickerSheet.faviconURL(for: "chase.") == nil)
        #expect(AccountIconPickerSheet.faviconURL(for: "my bank.com") == nil)
    }

    @Test func roundTripsSyncedLogoKeyAndRejectsUntrustedHosts() {
        let url = "https://t1.gstatic.com/faviconV2?client=SOCIAL&url=http://chase.com&size=128"
        let key = SyncedIcon.syncedLogoKey(forURL: url)
        #expect(key == "logo:\(url)")
        #expect(SyncedIcon.logoURL(forSynced: key) == url)
        #expect(SyncedIcon.localName(forSynced: key) == nil)
        #expect(SyncedIcon.logoURL(forSynced: "logo:http://t1.gstatic.com/faviconV2?url=http://chase.com") == nil)
        #expect(SyncedIcon.logoURL(forSynced: "logo:https://evil.example.com/beacon.png") == nil)
        #expect(SyncedIcon.logoURL(forSynced: "logo:javascript:alert(1)") == nil)
        #expect(SyncedIcon.logoURL(forSynced: "emoji:🏠") == nil)
    }

    @Test @MainActor func applySyncedStoresLogoURLWithoutOverwritingLocalUpload() throws {
        let suite = "AccountIconLogoURLTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(suite, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = AccountIconCustomizationStore(defaults: defaults, applicationSupportDirectory: tempDir)
        let logo = "https://t1.gstatic.com/faviconV2?client=SOCIAL&url=http://chase.com&size=128"

        store.applySynced(
            categories: [:],
            accounts: ["acc-1": .init(icon: SyncedIcon.syncedLogoKey(forURL: logo), color: "3478F6")],
            budgetID: "budget-1"
        )

        let synced = store.customization(for: "budget-1", accountID: "acc-1")
        #expect(synced?.logoURL == logo)
        #expect(synced?.symbolName == nil)
        #expect(synced?.photoFilename == nil)

        // Switching to a local uploaded photo is preserved on subsequent syncs.
        let localUpload = AccountIconCustomization(symbolName: nil, tintHex: "3478F6", photoFilename: "acc-2.jpg")
        if let data = try? JSONEncoder().encode(localUpload) {
            defaults.set(data, forKey: "accountIcon.budget-1.acc-2")
        }
        store.applySynced(
            categories: [:],
            accounts: ["acc-2": .init(icon: SyncedIcon.syncedLogoKey(forURL: logo), color: "3478F6")],
            budgetID: "budget-1"
        )
        let preserved = store.customization(for: "budget-1", accountID: "acc-2")
        #expect(preserved?.photoFilename == "acc-2.jpg")
        #expect(preserved?.logoURL == nil)
    }

    @Test @MainActor func setLogoAndLoadImageDownloadAndCacheSyncedLogo() async throws {
        let suite = "AccountIconLogoURLTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(suite, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let pngData = try #require(Self.onePixelPNGData())
        let session = StubTransport.session { _ in
            StubTransport.Response(status: 200, contentType: "image/png", body: pngData)
        }
        let store = AccountIconCustomizationStore(
            defaults: defaults,
            applicationSupportDirectory: tempDir,
            urlSession: session
        )
        let logo = "https://t1.gstatic.com/faviconV2?client=SOCIAL&url=http://chase.com&size=128"

        var reportedLogos: [String?] = []
        store.onChange = { change in
            if case .account(_, _, nil, _, let logoURL) = change {
                reportedLogos.append(logoURL)
            }
        }

        // setLogo writes disk file, bumps photoRevision, and notifies sync.
        let saved = await store.setLogo(pngData, logoURL: logo, budgetID: "budget-1", accountID: "acc-1")
        #expect(saved)
        #expect(store.photoRevision == 1)
        #expect(reportedLogos == [logo])

        store.setTint("E34D59", budgetID: "budget-1", accountID: "acc-1")
        #expect(reportedLogos == [logo, logo])

        // Synced logo without local file downloads once via injected URLSession and caches to disk.
        store.applySynced(
            categories: [:],
            accounts: ["acc-2": .init(icon: SyncedIcon.syncedLogoKey(forURL: logo), color: "3478F6")],
            budgetID: "budget-1"
        )
        let loaded = await store.loadImage(for: "budget-1", accountID: "acc-2")
        #expect(loaded != nil)
        #expect(store.customization(for: "budget-1", accountID: "acc-2")?.photoFilename == "acc-2.jpg")
        #expect(store.photoRevision == 2)
    }

    private static func onePixelPNGData() -> Data? {
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 2, height: 2))
        let image = renderer.image { context in
            UIColor.blue.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 2, height: 2))
        }
        return image.pngData()
    }
}
