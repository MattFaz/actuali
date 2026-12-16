import SwiftUI
import Testing
import UIKit
@testable import Actuali

/// The default status colors are Actua's on Android, so the dots and bars
/// read the same on both platforms.
struct CategoryProgressStateTests {
    private func hex(_ color: Color, dark: Bool) -> UInt32 {
        let traits = UITraitCollection(userInterfaceStyle: dark ? .dark : .light)
        var red: CGFloat = 0
        var green: CGFloat = 0
        var blue: CGFloat = 0
        UIColor(color).resolvedColor(with: traits).getRed(&red, green: &green, blue: &blue, alpha: nil)
        return UInt32(red * 255 + 0.5) << 16 | UInt32(green * 255 + 0.5) << 8 | UInt32(blue * 255 + 0.5)
    }

    @Test(arguments: [
        (CategoryProgressState.overspent, UInt32(0xe0201a), UInt32(0xef4444)),
        (.spent, 0x6b7280, 0x9ca3af),
        (.unassigned, 0x6b7280, 0x9ca3af),
        (.spending, 0x16a34a, 0x4ade80),
        (.funded, 0x16a34a, 0x4ade80),
    ])
    func tintMatchesActua(state: CategoryProgressState, light: UInt32, dark: UInt32) {
        #expect(hex(state.tint, dark: false) == light)
        #expect(hex(state.tint, dark: true) == dark)
    }
}
