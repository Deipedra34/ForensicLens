import Foundation
import ForensicLens
import ImageDecoding

/// The analyzed image, prepared for embedding directly in an HTML report
/// as a base64 `data:` URI.
///
/// Wherever a browser can display the original file as-is (BMP, JPEG,
/// PNG, WebP), the original bytes are embedded untouched -- no
/// decode/re-encode round trip, and the report shows exactly the file that
/// was analyzed. PPM/PGM
/// are the exception: no browser renders them, so those are re-encoded
/// from the already-decoded `PixelBuffer` into a BMP, which every major
/// browser does render. HEIF/HEIC is treated the same way, since only
/// Safari displays it.
public struct EmbeddedImage: Sendable, Equatable {
    public let mimeType: String
    public let bytes: [UInt8]

    /// Pixel dimensions of the image, used as the overlay coordinate
    /// space. `nil` when the image couldn't be decoded to pixels (a JPEG
    /// variant the decoder doesn't handle, a damaged JPEG, or
    /// `decoding.jpegPixels` turned off); no analyzer can have produced a
    /// region for such an image anyway, so the report simply shows it
    /// without an overlay layer.
    public let width: Int?
    public let height: Int?

    /// The EXIF orientation (1...8) the browser applies when it displays
    /// the embedded bytes. Only JPEG gets anything but 1: every major
    /// browser turns a JPEG upright from its EXIF tag, while support for
    /// the tag in PNG and WebP varies, so those are shown as stored (the
    /// report says `image-orientation: none` for them).
    public let orientation: Int

    public init(mimeType: String, bytes: [UInt8], width: Int?, height: Int?, orientation: Int = 1) {
        self.mimeType = mimeType
        self.bytes = bytes
        self.width = width
        self.height = height
        self.orientation = (1...8).contains(orientation) ? orientation : 1
    }

    /// Width and height as displayed: swapped when the orientation turns
    /// the image a quarter turn (5 to 8).
    public var displaySize: (width: Int, height: Int)? {
        guard let width, let height else { return nil }
        return orientation >= 5 ? (height, width) : (width, height)
    }

    /// Picks the cheapest browser-displayable representation of `image`,
    /// or returns `nil` if there's nothing displayable to embed.
    public static func from(_ image: ImageData) -> EmbeddedImage? {
        let width = image.pixels?.width
        let height = image.pixels?.height

        switch image.format {
        case .bmp?:
            return EmbeddedImage(mimeType: "image/bmp", bytes: image.rawBytes, width: width, height: height)
        case .jpeg?:
            return EmbeddedImage(mimeType: "image/jpeg", bytes: image.rawBytes, width: width, height: height, orientation: image.exifOrientation ?? 1)
        case .png?:
            return EmbeddedImage(mimeType: "image/png", bytes: image.rawBytes, width: width, height: height)
        case .webp?:
            return EmbeddedImage(mimeType: "image/webp", bytes: image.rawBytes, width: width, height: height)
        case .ppm?, .pgm?, .heif?, nil:
            guard let pixels = image.pixels else { return nil }
            return EmbeddedImage(mimeType: "image/bmp", bytes: ImageEncoder.encodeBMP(pixels), width: pixels.width, height: pixels.height)
        }
    }

    /// The complete `data:` URI for an `<img src>` attribute.
    public var dataURI: String {
        "data:\(mimeType);base64,\(Data(bytes).base64EncodedString())"
    }
}
