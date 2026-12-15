import SwiftUI
import Testing
import UIKit
@testable import Actuali

struct CatppuccinAccentTests {
    private func hex(_ color: UIColor, dark: Bool) -> UInt32 {
        var red: CGFloat = 0
        var green: CGFloat = 0
        var blue: CGFloat = 0
        color.resolvedColor(with: UITraitCollection(userInterfaceStyle: dark ? .dark : .light))
            .getRed(&red, green: &green, blue: &blue, alpha: nil)
        return UInt32(red * 255 + 0.5) << 16 | UInt32(green * 255 + 0.5) << 8 | UInt32(blue * 255 + 0.5)
    }

    /// Latte in light mode, Mocha in dark, as on Actua.
    @Test func accentsFollowLatteAndMocha() {
        #expect(hex(CatppuccinAccent.mauve.uiColor, dark: false) == 0x8839EF)
        #expect(hex(CatppuccinAccent.mauve.uiColor, dark: true) == 0xCBA6F7)
        #expect(hex(CatppuccinAccent.teal.uiColor, dark: false) == 0x179299)
        #expect(hex(CatppuccinAccent.teal.uiColor, dark: true) == 0x94E2D5)
    }

    @Test func thereAreFourteenDistinctAccents() {
        #expect(CatppuccinAccent.allCases.count == 14)
        let light = Set(CatppuccinAccent.allCases.map { hex($0.uiColor, dark: false) })
        let dark = Set(CatppuccinAccent.allCases.map { hex($0.uiColor, dark: true) })
        #expect(light.count == 14)
        #expect(dark.count == 14)
    }

    /// Filled accents keep their label readable: white on Latte, Mocha's base on its pastels.
    @Test func textOnAnAccentIsReadableInBothModes() {
        #expect(hex(CatppuccinAccent.blue.onAccentUIColor, dark: false) == 0xFFFFFF)
        #expect(hex(CatppuccinAccent.blue.onAccentUIColor, dark: true) == 0x1E1E2E)
    }
}
