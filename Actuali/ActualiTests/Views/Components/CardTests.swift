import SwiftUI
import Testing
@testable import Actuali

@MainActor
struct CardTests {
    /// Draws `view` on the page color in light mode and reads the pixel at `point`.
    private func color(of view: some View, at point: CGPoint) throws -> [UInt8] {
        let renderer = ImageRenderer(content: view
            .background(Color(.systemGroupedBackground))
            .environment(\.colorScheme, .light))
        renderer.scale = 1
        let image = try #require(renderer.cgImage)
        let pixel = try #require(image.cropping(to: CGRect(origin: point, size: CGSize(width: 1, height: 1))))
        var bytes = [UInt8](repeating: 0, count: 4)
        let context = try #require(CGContext(
            data: &bytes, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return bytes
    }

    private var box: some View {
        Color.clear.frame(width: 100, height: 100)
    }

    private let corner = CGPoint(x: 1, y: 1)
    private let middle = CGPoint(x: 50, y: 50)

    @Test func cardIsWhiteAndRoundedOnTheGrayPage() throws {
        let page = try color(of: box, at: middle)
        #expect(try color(of: box.card(), at: middle) == [255, 255, 255, 255])
        #expect(page != [255, 255, 255, 255])
        #expect(try color(of: box.card(), at: corner) == page)
    }

    @Test func heroCardIsTintedAndRoundedLikeACard() throws {
        #expect(try color(of: box.heroCard(), at: middle) != color(of: box.card(), at: middle))
        #expect(try color(of: box.heroCard(), at: corner) == color(of: box, at: middle))
    }

    @Test func cardCornerIsContinuousLikeAGroupedSection() {
        #expect(RoundedRectangle.card.style == .continuous)
    }
}
