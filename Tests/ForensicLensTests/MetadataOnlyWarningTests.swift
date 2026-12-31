import XCTest
import ImageDecoding
@testable import forensiclens_cli

/// The single-image commands warn on stderr when an image's score can only
/// come from metadata checks (see `CLI.metadataOnlyWarning(for:)`).
final class MetadataOnlyWarningTests: XCTestCase {
    private func fixture(_ name: String) throws -> [UInt8] {
        [UInt8](try Data(contentsOf: JPEGReferenceTests.directory.appendingPathComponent(name)))
    }

    func testAnUnsupportedJPEGVariantGetsAWarningThatNamesIt() throws {
        let image = try ImageData.load(fixture("unsupported/cmyk.jpg"))
        let warning = try XCTUnwrap(CLI.metadataOnlyWarning(for: image))
        XCTAssertTrue(warning.hasPrefix("Warning: only metadata checks could run"), warning)
        XCTAssertTrue(warning.contains("CMYK"), warning)
    }

    func testAJPEGLoadedWithDecodingOffGetsAWarning() throws {
        let image = try ImageData.load(fixture("color-420-q90.jpg"), options: ImageData.LoadOptions(decodeJPEGPixels: false))
        let warning = try XCTUnwrap(CLI.metadataOnlyWarning(for: image))
        XCTAssertTrue(warning.contains("decoding.jpegPixels"), warning)
    }

    func testADecodedImageGetsNoWarning() throws {
        XCTAssertNil(CLI.metadataOnlyWarning(for: try ImageData.load(fixture("color-420-q90.jpg"))))
    }
}
