import Foundation
import XCTest
@testable import HTMLReporting
import ImageDecoding
@testable import ForensicLens

/// Pixels stay in stored orientation for every analyzer; the EXIF
/// orientation only decides how the HTML report lays region overlays over
/// a JPEG the browser shows upright.
final class ExifOrientationTests: XCTestCase {
    /// The 37x29 reference JPEG with an Exif APP1 segment carrying
    /// `orientation` inserted after its start-of-image marker.
    private func orientedJPEG(_ orientation: UInt16) throws -> [UInt8] {
        let jpeg = [UInt8](try Data(contentsOf: JPEGReferenceTests.directory.appendingPathComponent("color-420-q90.jpg")))
        let tiff = ExifFixtureBuilder.build(ifd0Fields: [.init(tag: 0x0112, value: .short(orientation))], subIFDFields: [])
        let payload = Array("Exif\0\0".utf8) + tiff
        let length = payload.count + 2
        return Array(jpeg[0..<2]) + [0xFF, 0xE1, UInt8(length >> 8), UInt8(length & 0xFF)] + payload + Array(jpeg[2...])
    }

    func testOrientationIsReadButPixelsStayAsStored() throws {
        let image = try ImageData.load(orientedJPEG(6))
        XCTAssertEqual(image.exifOrientation, 6)
        let pixels = try XCTUnwrap(image.pixels)
        XCTAssertEqual(pixels.width, 37)
        XCTAssertEqual(pixels.height, 29)
        XCTAssertNil(try ImageData.load(orientedJPEG(9)).exifOrientation, "out of range")
        XCTAssertNil(try ImageData.load(Fixtures.jpegBytes(make: "Cam")).exifOrientation, "no tag")
    }

    func testOverlaysFollowTheOrientationTheBrowserApplies() throws {
        let region = Region(x: 1, y: 2, width: 3, height: 4)
        let finding = AnalyzerFinding(analyzerID: "clone", score: 60, summary: "One pair.", indicators: [
            Indicator(message: "Pair.", weight: 20, regions: [region]),
        ])
        let report = ForensicReport(overallScore: 60, verdict: "suspicious", findings: [finding])
        let html = HTMLReportGenerator().render(report: report, image: try ImageData.load(orientedJPEG(6)), sourcePath: "turned.jpg")

        // Displayed a quarter turn clockwise: 29 wide, 37 high.
        XCTAssertTrue(html.contains("width=\"29\" height=\"37\" style=\"image-orientation: from-image\""), html)
        XCTAssertTrue(html.contains("viewBox=\"0 0 29 37\""))
        XCTAssertTrue(html.contains("<g transform=\"matrix(0 1 -1 0 29 0)\">"))
        // The region itself keeps its stored-pixel coordinates.
        XCTAssertTrue(html.contains("<rect class=\"overlay\" data-analyzer=\"clone\" x=\"1\" y=\"2\" width=\"3\" height=\"4\">"))

        let upright = HTMLReportGenerator().render(report: report, image: try ImageData.load(orientedJPEG(1)), sourcePath: "upright.jpg")
        XCTAssertTrue(upright.contains("width=\"37\" height=\"29\" style=\"image-orientation: none\""))
        XCTAssertTrue(upright.contains("viewBox=\"0 0 37 29\""))
        XCTAssertFalse(upright.contains("<g transform="))
    }

    /// Where each orientation must put the stored image's top-left and
    /// top-right corners, for a stored image 4 wide and 3 high.
    func testEveryOrientationTransformMovesTheCornersCorrectly() throws {
        let w = 4, h = 3
        let expected: [Int: (topLeft: (Int, Int), topRight: (Int, Int))] = [
            2: ((4, 0), (0, 0)), // mirrored: the top-left corner shows at the top right
            3: ((4, 3), (0, 3)), // upside down
            4: ((0, 3), (4, 3)), // flipped top to bottom
            5: ((0, 0), (0, 4)), // transposed: the top row becomes the left column
            6: ((3, 0), (3, 4)), // clockwise: the top row becomes the right column
            7: ((3, 4), (3, 0)), // transversed
            8: ((0, 4), (0, 0)), // counterclockwise: the top row becomes the left column, upward
        ]
        XCTAssertNil(HTMLReportGenerator.orientationTransform(1, width: w, height: h))
        for (orientation, corners) in expected {
            let text = try XCTUnwrap(HTMLReportGenerator.orientationTransform(orientation, width: w, height: h))
            let m = text.dropFirst("matrix(".count).dropLast().split(separator: " ").compactMap { Int($0) }
            XCTAssertEqual(m.count, 6)
            func apply(_ x: Int, _ y: Int) -> (Int, Int) { (m[0] * x + m[2] * y + m[4], m[1] * x + m[3] * y + m[5]) }
            XCTAssertTrue(apply(0, 0) == corners.topLeft, "orientation \(orientation): top-left went to \(apply(0, 0))")
            XCTAssertTrue(apply(w, 0) == corners.topRight, "orientation \(orientation): top-right went to \(apply(w, 0))")
        }
    }
}
