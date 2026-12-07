import Testing
import UIKit
@testable import Actuali

@MainActor
struct ReceiptImagePreparerTests {
    private func png(width: CGFloat, height: CGFloat) -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format).pngData { context in
            UIColor.white.setFill()
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }
    }

    /// Providers bill by pixel count and shrink anything larger themselves.
    @Test func aLargePhotoIsShrunkToTheLongEdgeLimitAsJPEG() throws {
        let prepared = try #require(ReceiptImagePreparer.prepare(png(width: 3136, height: 1000)))
        let image = try #require(UIImage(data: prepared.data))

        #expect(prepared.mediaType == "image/jpeg")
        #expect(image.size.width * image.scale == 1568)
        #expect(image.size.height * image.scale == 500)
    }

    @Test func aSmallPhotoKeepsItsSize() throws {
        let prepared = try #require(ReceiptImagePreparer.prepare(png(width: 400, height: 300)))
        let image = try #require(UIImage(data: prepared.data))

        #expect(image.size.width * image.scale == 400)
        #expect(image.size.height * image.scale == 300)
    }

    @Test func dataThatIsNotAnImageIsRejected() {
        #expect(ReceiptImagePreparer.prepare(Data("not an image".utf8)) == nil)
    }
}
