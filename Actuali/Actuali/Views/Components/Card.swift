import SwiftUI

extension Shape where Self == RoundedRectangle {
    /// The corner every card shares, flat or glass (DESIGN.md).
    static var card: RoundedRectangle {
        RoundedRectangle(cornerRadius: 24, style: .continuous)
    }
}

extension View {
    /// A flat card on a grouped page, in the fill and corners a grouped
    /// `List` or `Form` gives its sections (DESIGN.md). Clipped, as charts
    /// draw to the card's edge.
    func card() -> some View {
        background(Color(.secondarySystemGroupedBackground))
            .clipShape(.card)
    }

    /// The one card a screen leads with: a flat card tinted with the accent.
    /// Not glass, as it scrolls with the page (DESIGN.md).
    func heroCard() -> some View {
        background(Color.accentColor.opacity(0.12)).card()
    }
}
