import SwiftUI

/// A screen's More menu at the end of the toolbar. On iOS 27 it is the
/// system's overflow menu, which also takes in toolbar items that don't fit; a
/// menu of our own would end up nested inside that one.
struct MoreToolbarMenu<Items: View>: ToolbarContent {
    @ViewBuilder let items: Items

    var body: some ToolbarContent {
        // SwiftUI.swiftinterface reports -user-module-version 8.2.11 in
        // Xcode 27.3. The iOS 26 SDK has no ToolbarOverflowMenu.
        #if canImport(SwiftUI, _version: 8)
        if #available(iOS 27.0, *) {
            ToolbarOverflowMenu { items.tint(.primary) }
        } else {
            menu
        }
        #else
        menu
        #endif
    }

    private var menu: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Menu("More", systemImage: "ellipsis") { items }
                .tint(.primary)
        }
    }
}
