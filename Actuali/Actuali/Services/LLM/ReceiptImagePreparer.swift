import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Shrinks a photo before it is sent. Providers bill images by their pixel
/// count, and Sonnet 5.5 downscales anything over 2576 px on the long edge
/// itself, so sending more only costs more. A lower cap would shrink a phone
/// screenshot (about 2556 px tall) and blur the small print of a long order
/// or a photographed paper receipt.
enum ReceiptImagePreparer {
    static let maxLongEdge = 2576

    /// A JPEG no larger than `maxLongEdge`, or nil when `data` isn't an image.
    /// Runs off the main actor because decoding a 12-megapixel photo is slow
    /// enough to stall the reading spinner. The thumbnailer decodes straight to the
    /// target size and applies the photo's orientation.
    @concurrent
    static func prepare(_ data: Data) async -> ReceiptImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxLongEdge,
        ]
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        let jpeg = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            jpeg, UTType.jpeg.identifier as CFString, 1, nil
        ) else { return nil }
        CGImageDestinationAddImage(
            destination, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary
        )
        guard CGImageDestinationFinalize(destination) else { return nil }
        return ReceiptImage(data: jpeg as Data, mediaType: "image/jpeg")
    }
}
