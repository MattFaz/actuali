import SwiftUI
import UIKit

/// A SwiftUI view rendered to RGBA pixels, for tests that check what is drawn where.
struct RenderedPixels {
    let width: Int
    let height: Int
    private let bytes: [UInt8]

    /// Rendered at 1x so a point is a pixel. `ImageRenderer` has no background of its own, so
    /// unfilled areas read as alpha 0.
    @MainActor
    init(_ view: some View, scheme: ColorScheme = .light, width: CGFloat) throws {
        let renderer = ImageRenderer(content: view.environment(\.colorScheme, scheme).frame(width: width))
        renderer.scale = 1
        guard let image = renderer.uiImage?.cgImage else { throw RenderError.noImage }
        self.width = image.width
        self.height = image.height
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let drawn = bytes.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(
                data: buffer.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
                bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            return true
        }
        guard drawn else { throw RenderError.noImage }
        self.bytes = bytes
    }

    enum RenderError: Error { case noImage }

    /// The pixel at (x, y) from the top-left, as 0...1 components.
    func color(x: Int, y: Int) -> (r: Double, g: Double, b: Double, a: Double) {
        let offset = (y * width + x) * 4
        let alpha = Double(bytes[offset + 3]) / 255
        // Premultiplied, so divide back out; an empty pixel stays black.
        func component(_ index: Int) -> Double {
            alpha == 0 ? 0 : Double(bytes[offset + index]) / 255 / alpha
        }
        return (component(0), component(1), component(2), alpha)
    }

    /// Whether the pixel at (x, y) is within `tolerance` of `expected` on every channel.
    func matches(_ expected: UIColor, x: Int, y: Int, tolerance: Double = 0.03) -> Bool {
        var (r, g, b, a): (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0)
        expected.getRed(&r, green: &g, blue: &b, alpha: &a)
        let actual = color(x: x, y: y)
        return abs(actual.r - r) <= tolerance && abs(actual.g - g) <= tolerance
            && abs(actual.b - b) <= tolerance && abs(actual.a - a) <= tolerance
    }
}

/// `top` laid over an opaque `bottom`.
func composite(_ top: UIColor, over bottom: UIColor) -> UIColor {
    var (tr, tg, tb, ta): (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0)
    var (br, bg, bb, ba): (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0)
    top.getRed(&tr, green: &tg, blue: &tb, alpha: &ta)
    bottom.getRed(&br, green: &bg, blue: &bb, alpha: &ba)
    return UIColor(
        red: tr * ta + br * (1 - ta), green: tg * ta + bg * (1 - ta), blue: tb * ta + bb * (1 - ta), alpha: 1
    )
}
