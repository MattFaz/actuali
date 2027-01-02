import SwiftUI
import Testing
@testable import Actuali

@MainActor
struct CardTests {
    private let light = UITraitCollection(userInterfaceStyle: .light)
    private var page: UIColor {
        .systemGroupedBackground.resolvedColor(with: light)
    }

    private var box: some View {
        Color.clear.frame(width: 100, height: 100)
    }

    private func pixels(_ view: some View) throws -> RenderedPixels {
        try RenderedPixels(view.background(Color(.systemGroupedBackground)), width: 100)
    }

    @Test func cardIsWhiteAndRoundedOnTheGrayPage() throws {
        let card = try pixels(box.card())
        #expect(card.matches(.white, x: 50, y: 50))
        #expect(!card.matches(page, x: 50, y: 50))
        #expect(card.matches(page, x: 1, y: 1))
    }

    @Test func heroCardIsTintedAndRoundedLikeACard() throws {
        let hero = try pixels(box.heroCard())
        #expect(!hero.matches(.white, x: 50, y: 50))
        #expect(hero.matches(page, x: 1, y: 1))
    }

    @Test func cardCornerIsContinuousLikeAGroupedSection() {
        #expect(RoundedRectangle.card.style == .continuous)
    }
}
