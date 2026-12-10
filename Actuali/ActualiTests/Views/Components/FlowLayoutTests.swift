import SwiftUI
import Testing
import UIKit
@testable import Actuali

struct FlowLayoutTests {
    /// The flow is placed in bounds only as wide as its widest line, and
    /// breaking again there is not exact: the break check adds
    /// `(width + spacing) + item` where the line's width was summed as
    /// `width + (spacing + item)`, and in floating point the first can come
    /// out larger. These widths make it 44.900000000000006 against 44.9, so a
    /// layout that broke again at `bounds` would put the second block on a
    /// line it never measured, below its own height.
    @Test @MainActor func placesOnlyTheLinesItMeasured() throws {
        let (first, second, spacing): (CGFloat, CGFloat, CGFloat) = (30.2, 10.7, 4)
        // The premise: these widths do round differently in the two orders.
        #expect((first + spacing) + second > first + (spacing + second))

        let blockHeight: CGFloat = 10
        let margin: CGFloat = 30
        // Whole-point heights, so the image has no partly covered edge row.
        func rendered(_ widths: [CGFloat]) throws -> CGImage {
            let renderer = ImageRenderer(content: FlowLayout(spacing: spacing, lineSpacing: 2) {
                ForEach(Array(widths.enumerated()), id: \.offset) { _, width in
                    Color.black.frame(width: width, height: blockHeight)
                }
            }
            .frame(width: 100, alignment: .leading)
            .padding(.bottom, margin)
            .background(.white))
            renderer.scale = 1
            return try #require(renderer.uiImage?.cgImage)
        }

        let image = try rendered([first, second])
        #expect(CGFloat(image.height) == blockHeight + margin, "both blocks measured onto one line")
        let below = try #require(image.cropping(to: CGRect(
            x: 0, y: CGFloat(image.height) - margin, width: 100, height: margin
        )))
        let blank = try rendered([])
        #expect(UIImage(cgImage: below).pngData() == UIImage(cgImage: blank).pngData())
    }
}
