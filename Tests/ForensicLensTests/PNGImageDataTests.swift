import XCTest
import HTMLReporting
@testable import ImageDecoding

/// PNG as a first-class format: recognized by its signature, decoded by
/// `ImageData.load`, and embedded as-is in HTML reports.
final class PNGImageDataTests: XCTestCase {
    private let rgb: [UInt8] = [10, 20, 30, 40, 50, 60, 70, 80, 90, 100, 110, 120]

    private func twoByTwo() -> [UInt8] {
        TestPNGEncoder.file(
            header: TestPNGEncoder.header(width: 2, height: 2),
            raw: [0] + Array(rgb[0..<6]) + [0] + Array(rgb[6..<12])
        )
    }

    func testPNGIsDetectedBySignature() {
        XCTAssertEqual(ImageFormat.detect(from: twoByTwo()), .png)
        XCTAssertEqual(ImageFormat.png.displayName, "PNG")
        XCTAssertEqual(ImageFormat.png.fileExtensions, ["png"])
        XCTAssertNil(ImageFormat.detect(from: [0x89, 0x50, 0x4E, 0x47]))
    }

    func testImageDataDecodesPNGPixels() throws {
        let image = try ImageData.load(twoByTwo())
        XCTAssertEqual(image.format, .png)
        XCTAssertNil(image.pixelDecodingFailure)
        XCTAssertEqual(image.pixels, try PixelBuffer(width: 2, height: 2, channels: 3, pixels: rgb))
    }

    func testDamagedPNGIsAnError() {
        // Unlike JPEG, a PNG carries no metadata worth analyzing without its
        // pixels, so a decoding failure is reported rather than skipped.
        let bytes = twoByTwo()
        XCTAssertThrowsError(try ImageData.load(Array(bytes.prefix(bytes.count - 20)))) { error in
            XCTAssertEqual(error as? ImageDecodingError, .truncatedData)
        }
        var badCRC = bytes
        badCRC[29] ^= 0xFF // first byte of the IHDR CRC
        XCTAssertThrowsError(try ImageData.load(badCRC)) { error in
            XCTAssertEqual(error as? ImageDecodingError, .corruptData("CRC mismatch in the IHDR chunk"))
        }
    }

    func testPNGErrorsMapToImageDecodingErrors() {
        XCTAssertEqual(ImageDecodingError(PNGDecodingError.notPNG), .badMagicNumber)
        XCTAssertEqual(ImageDecodingError(PNGDecodingError.truncated), .truncatedData)
        XCTAssertEqual(ImageDecodingError(PNGDecodingError.unsupported("x")), .unsupportedFormat("PNG with x"))
        XCTAssertEqual(ImageDecodingError(PNGDecodingError.corrupt("y")), .corruptData("y"))
    }

    func testHTMLReportsEmbedTheOriginalPNG() throws {
        let image = try ImageData.load(twoByTwo())
        let embedded = try XCTUnwrap(EmbeddedImage.from(image))
        XCTAssertEqual(embedded.mimeType, "image/png")
        XCTAssertEqual(embedded.bytes, image.rawBytes)
        XCTAssertEqual(embedded.width, 2)
        XCTAssertEqual(embedded.height, 2)
    }
}
