import Foundation
import SwiftUI
import Testing
import UIKit
@testable import Actuali

@Suite(.serialized) @MainActor
struct BudgetStoreAccentTests {
    private func restoring(_ body: () -> Void) {
        let keys = [CatppuccinAccent.defaultsKey, "categoryStatusDotColors"]
        let saved = keys.map { UserDefaults.standard.object(forKey: $0) }
        defer {
            for (key, value) in zip(keys, saved) {
                if let value {
                    UserDefaults.standard.set(value, forKey: key)
                } else {
                    UserDefaults.standard.removeObject(forKey: key)
                }
            }
        }
        body()
    }

    private func lightHex(_ color: Color) -> UInt32 {
        var red: CGFloat = 0
        var green: CGFloat = 0
        var blue: CGFloat = 0
        UIColor(color).resolvedColor(with: UITraitCollection(userInterfaceStyle: .light))
            .getRed(&red, green: &green, blue: &blue, alpha: nil)
        return UInt32(red * 255 + 0.5) << 16 | UInt32(green * 255 + 0.5) << 8 | UInt32(blue * 255 + 0.5)
    }

    @Test func choosingAnAccentPersistsAndDefaultClearsIt() {
        restoring {
            let store = BudgetStore.previewInstance()
            store.accent = .teal
            #expect(CatppuccinAccent.persisted == .teal)
            store.accent = nil
            #expect(CatppuccinAccent.persisted == nil)
        }
    }

    @Test func anUnknownSavedAccentFallsBackToTheDefault() {
        restoring {
            UserDefaults.standard.set("not-a-color", forKey: CatppuccinAccent.defaultsKey)
            #expect(CatppuccinAccent.persisted == nil)
        }
    }

    /// With an accent on, balances and the on-track and overspent statuses
    /// take Catppuccin's Green and Red; a status the user colored keeps theirs.
    @Test func anAccentTurnsBalancesCatppuccinGreenAndRed() {
        restoring {
            let store = BudgetStore.previewInstance()
            store.resetCategoryStatusDotColor(for: .funded)
            store.setCategoryStatusDotColor(Color(red: 0, green: 0, blue: 1), for: .overspent)
            store.accent = nil
            #expect(lightHex(store.categoryStatusDotColor(for: .funded)) == 0x16a34a)
            #expect(lightHex(balanceColor(for: 100)) != 0x40a02b)

            store.accent = .teal
            #expect(lightHex(store.categoryStatusDotColor(for: .funded)) == 0x40a02b)
            #expect(lightHex(store.categoryStatusDotColor(for: .overspent)) == 0x0000ff)
            #expect(lightHex(balanceColor(for: 100)) == 0x40a02b)
            #expect(lightHex(balanceColor(for: -100)) == 0xd20f39)
            #expect(lightHex(budgetResultColor(-100, isMasked: false)) == 0xd20f39)
            store.resetCategoryStatusDotColor(for: .overspent)
        }
    }
}
