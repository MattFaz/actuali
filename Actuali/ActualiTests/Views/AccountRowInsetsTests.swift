import SwiftUI
import Testing
@testable import Actuali

/// Account rows set their own inset where the stock one goes wrong: a wide
/// window, where it collapses, and beside a side bar, where the card moves in.
/// A plain phone must keep the stock insets, which these cases pin too.
@Suite("Account row insets")
struct AccountRowInsetsTests {
    @Test("A plain phone keeps the stock insets")
    func phoneKeepsStockInsets() {
        #expect(AccountsListView.rowInsets(sizeClass: .compact, cardMargins: EdgeInsets()) == nil)
        #expect(AccountsListView.rowInsets(sizeClass: nil, cardMargins: EdgeInsets()) == nil)
    }

    @Test("A wide window gets a fixed 16 pt inset")
    func wideWindowInset() {
        let insets = AccountsListView.rowInsets(sizeClass: .regular, cardMargins: EdgeInsets())

        #expect(insets == EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
    }

    @Test("The content moves with the card the margin pulls away from the bar")
    func contentFollowsTheCard() {
        let insets = AccountsListView.rowInsets(
            sizeClass: .compact,
            cardMargins: EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 20)
        )

        #expect(insets == EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 36))
    }

    @Test("A bar on the leading edge moves the leading inset instead")
    func leadingBar() {
        let insets = AccountsListView.rowInsets(
            sizeClass: .compact,
            cardMargins: EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 0)
        )

        #expect(insets == EdgeInsets(top: 0, leading: 36, bottom: 0, trailing: 16))
    }
}
