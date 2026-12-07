import UIKit

/// Shrinks a picked photo to what a vision model can use. Providers bill
/// images by their pixel count and downscale anything larger than about
/// 1568 px on the long edge themselves, so sending more only costs more.
enum ReceiptImagePreparer {
    static let maxLongEdge: CGFloat = 1568

    /// A JPEG no larger than `maxLongEdge`, or nil when `data` isn't an image.
    @MainActor
    static func prepare(_ data: Data) -> ReceiptImage? {
        guard let image = UIImage(data: data) else { return nil }
        let pixels = CGSize(width: image.size.width * image.scale, height: image.size.height * image.scale)
        let longEdge = max(pixels.width, pixels.height)
        guard longEdge > 0 else { return nil }
        let ratio = min(1, maxLongEdge / longEdge)
        let size = CGSize(
            width: max(1, (pixels.width * ratio).rounded()),
            height: max(1, (pixels.height * ratio).rounded())
        )
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let jpeg = UIGraphicsImageRenderer(size: size, format: format).jpegData(withCompressionQuality: 0.8) { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
        return ReceiptImage(data: jpeg, mediaType: "image/jpeg")
    }
}
