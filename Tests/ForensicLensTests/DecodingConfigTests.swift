import Foundation
import XCTest
import ImageDecoding
@testable import ForensicLens

/// The `decoding` section of `forensiclens.yaml`, which can turn JPEG pixel
/// decoding off to get the 3.6 metadata-only JPEG analysis back.
final class DecodingConfigTests: XCTestCase {
    func testJPEGPixelsAreDecodedByDefault() {
        XCTAssertTrue(ForensicLensConfig.default.decoding.jpegPixels)
        XCTAssertEqual(ForensicLensConfig.default.imageLoadOptions, .default)
    }

    func testDecodingSectionIsParsed() throws {
        let config = try ConfigLoader.parse("decoding:\n  jpegPixels: false")
        XCTAssertFalse(config.decoding.jpegPixels)
        XCTAssertFalse(config.imageLoadOptions.decodeJPEGPixels)
        XCTAssertEqual(config.ela, ForensicLensConfig.default.ela)
    }

    func testInvalidDecodingValuesAreRejected() {
        XCTAssertThrowsError(try ConfigLoader.parse("decoding:\n  jpegPixels: maybe")) { error in
            XCTAssertEqual(error as? ConfigError, .invalidValue(key: "jpegPixels", value: "maybe"))
        }
        XCTAssertThrowsError(try ConfigLoader.parse("decoding:\n  pngPixels: false")) { error in
            XCTAssertEqual(error as? ConfigError, .unknownKey(section: "decoding", key: "pngPixels"))
        }
    }

    func testShippedConfigDocumentsTheDecodingDefaults() throws {
        let path = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("forensiclens.yaml")
            .path
        XCTAssertEqual(try ConfigLoader.load(contentsOfFile: path).decoding, ForensicLensConfig.DecodingConfig.default)
    }

    func testTurningJPEGPixelsOffLoadsJPEGForMetadataOnly() throws {
        let bytes = [UInt8](try Data(contentsOf: JPEGReferenceTests.directory.appendingPathComponent("color-420-q90.jpg")))
        let options = try ConfigLoader.parse("decoding:\n  jpegPixels: false").imageLoadOptions
        let image = try ImageData.load(bytes, options: options)
        XCTAssertEqual(image.format, .jpeg)
        XCTAssertNil(image.pixels)
        XCTAssertEqual(image.pixelDecodingFailure, ImageData.jpegDecodingDisabled)
        XCTAssertNotNil(try ImageData.load(bytes).pixels)
    }

    func testTurningJPEGPixelsOffLeavesOtherFormatsAlone() throws {
        let bmp = try ImageEncoder.encodeBMP(PixelBuffer(width: 2, height: 2, channels: 3, pixels: [UInt8](repeating: 9, count: 12)))
        XCTAssertNotNil(try ImageData.load(bmp, options: ImageData.LoadOptions(decodeJPEGPixels: false)).pixels)
    }
}
