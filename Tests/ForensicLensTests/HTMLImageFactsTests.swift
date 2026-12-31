import XCTest
import ImageDecoding
@testable import HTMLReporting

/// The HTML report's line about the file (format, size, JPEG quality) and
/// its notice when only metadata could be checked.
final class HTMLImageFactsTests: XCTestCase {
    private func fixture(_ name: String) throws -> ImageData {
        try ImageData.load([UInt8](Data(contentsOf: JPEGReferenceTests.directory.appendingPathComponent(name))))
    }

    func testAJPEGShowsItsSizeAndQuality() throws {
        let html = HTMLReportGenerator().imageFacts(try fixture("color-420-q50.jpg"))
        XCTAssertTrue(html.contains("JPEG, 37 x 29 px, saved at quality 50"), html)
        XCTAssertFalse(html.contains("metadata-only"), html)
    }

    func testAnUndecodedJPEGSaysOnlyMetadataWasChecked() throws {
        let html = HTMLReportGenerator().imageFacts(try fixture("unsupported/cmyk.jpg"))
        XCTAssertTrue(html.contains("class=\"card metadata-only\""), html)
        XCTAssertTrue(html.contains("CMYK"), html)
        XCTAssertFalse(html.contains(" px"), "no size without decoded pixels: \(html)")
    }

    func testOtherFormatsGetNoQuality() throws {
        let buffer = try PixelBuffer(width: 2, height: 1, channels: 1, pixels: [0, 255])
        let html = HTMLReportGenerator().imageFacts(try ImageData.load(ImageEncoder.encodePPM(buffer)))
        XCTAssertTrue(html.contains("2 x 1 px"), html)
        XCTAssertFalse(html.contains("quality"), html)
    }
}
