import Foundation
import XCTest
import ImageDecoding

/// How `ImageData.load` treats JPEG: pixels decoded when the decoder can,
/// and a metadata-only image with the reason recorded when it can't.
final class JPEGImageDataTests: XCTestCase {
    private func fixture(_ name: String) throws -> [UInt8] {
        [UInt8](try Data(contentsOf: JPEGReferenceTests.directory.appendingPathComponent(name)))
    }

    func testJPEGPixelsAreDecoded() throws {
        let bytes = try fixture("color-420-progressive.jpg")
        let image = try ImageData.load(bytes)
        XCTAssertEqual(image.format, .jpeg)
        let pixels = try XCTUnwrap(image.pixels)
        XCTAssertEqual(pixels, try JPEGDecoder.decode(bytes))
        XCTAssertNil(image.pixelDecodingFailure)
    }

    func testUnsupportedJPEGFallsBackToMetadataOnly() throws {
        let image = try ImageData.load(fixture("unsupported/cmyk.jpg"))
        XCTAssertEqual(image.format, .jpeg)
        XCTAssertNil(image.pixels)
        XCTAssertEqual(image.pixelDecodingFailure, "Unsupported image format variant: JPEG with CMYK or YCCK color (four components)")
    }

    func testDamagedJPEGFallsBackToMetadataOnly() throws {
        let bytes = try fixture("color-444-q90.jpg")
        let image = try ImageData.load(Array(bytes.prefix(bytes.count * 2 / 3)))
        XCTAssertNil(image.pixels)
        XCTAssertEqual(image.pixelDecodingFailure, ImageDecodingError.truncatedData.description)

        let empty = try ImageData.load([0xFF, 0xD8, 0xFF, 0xD9])
        XCTAssertNil(empty.pixels)
        XCTAssertEqual(empty.pixelDecodingFailure, "Corrupt or unsupported image data: no frame header")
    }

    func testFailureReasonIsOnlyKeptWithoutPixels() throws {
        let pixels = try PixelBuffer(width: 1, height: 1, channels: 1, pixels: [0])
        XCTAssertNil(ImageData(rawBytes: [], pixels: pixels, format: .bmp, pixelDecodingFailure: "ignored").pixelDecodingFailure)
    }
}
