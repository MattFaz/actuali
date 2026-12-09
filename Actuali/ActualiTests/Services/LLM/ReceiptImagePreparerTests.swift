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

    /// Providers bill by pixel count, so a large photo is capped.
    @Test func aLargePhotoIsShrunkToTheLongEdgeLimitAsJPEG() async throws {
        let prepared = try await #require(ReceiptImagePreparer.prepare(png(width: 5152, height: 1000)))
        let image = try #require(UIImage(data: prepared.data))

        #expect(prepared.mediaType == "image/jpeg")
        #expect(image.size.width * image.scale == 2576)
        #expect(image.size.height * image.scale == 500)
    }

    @Test func aSmallPhotoKeepsItsSize() async throws {
        let prepared = try await #require(ReceiptImagePreparer.prepare(png(width: 400, height: 300)))
        let image = try #require(UIImage(data: prepared.data))

        #expect(image.size.width * image.scale == 400)
        #expect(image.size.height * image.scale == 300)
    }

    @Test func dataThatIsNotAnImageIsRejected() async {
        #expect(await ReceiptImagePreparer.prepare(Data("not an image".utf8)) == nil)
    }

    /// A phone screenshot fits under the limit, so its small print isn't blurred.
    @Test func aPhoneScreenshotIsSentAtFullSize() async throws {
        let prepared = try await #require(ReceiptImagePreparer.prepare(png(width: 1179, height: 2556)))
        let image = try #require(UIImage(data: prepared.data))

        #expect(image.size.height * image.scale == 2556)
    }

    /// Opening the camera without this purpose string crashes the app.
    @Test func cameraUsageDescriptionIsPresent() {
        let text = Bundle.main.object(forInfoDictionaryKey: "NSCameraUsageDescription") as? String
        #expect(text?.isEmpty == false)
    }
}
