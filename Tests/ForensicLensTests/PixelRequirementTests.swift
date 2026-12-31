import Foundation
import XCTest
import ImageDecoding
@testable import ForensicLens

/// A file whose pixels couldn't be decoded still gets its metadata
/// analyzed, and every pixel-based analyzer says why it couldn't run.
final class PixelRequirementTests: XCTestCase {
    private let pixelAnalyzers = ["ela", "clone", "doublecompression", "prnu", "cfa", "jpegghost", "aigenerated", "noiselevel"]

    private func cmykImage() throws -> ImageData {
        try ImageData.load([UInt8](Data(contentsOf: JPEGReferenceTests.directory.appendingPathComponent("unsupported/cmyk.jpg"))))
    }

    func testEachPixelAnalyzerNamesTheDecodingFailure() throws {
        var config = ForensicLensConfig.default
        config.ela.enabled = true
        config.cloneDetection.enabled = true
        config.doubleCompression.enabled = true
        config.prnu.enabled = true
        config.cfa.enabled = true
        config.jpegGhost.enabled = true
        config.aiGenerated.enabled = true
        config.noiseLevel.enabled = true
        let report = ForensicLensEngine(config: config).run(on: try cmykImage())
        for id in pixelAnalyzers {
            let finding = try XCTUnwrap(report.findings.first { $0.analyzerID == id }, id)
            XCTAssertEqual(finding.score, 0, id)
            XCTAssertTrue(finding.summary.contains("requires decoded pixel data, but this image has none: Unsupported image format variant: JPEG with CMYK or YCCK color (four components)"), "\(id): \(finding.summary)")
        }
        let metadata = try XCTUnwrap(report.findings.first { $0.analyzerID == "metadata" })
        XCTAssertFalse(metadata.summary.contains("Could not run"), metadata.summary)
    }

    func testTurningJPEGDecodingOffIsGivenAsTheReason() throws {
        let bytes = [UInt8](try Data(contentsOf: JPEGReferenceTests.directory.appendingPathComponent("color-420-q90.jpg")))
        let image = try ImageData.load(bytes, options: ImageData.LoadOptions(decodeJPEGPixels: false))
        XCTAssertThrowsError(try image.requirePixels(for: "ELA")) { error in
            XCTAssertEqual(error as? AnalyzerError, .unsupportedInput("ELA requires decoded pixel data, but this image has none: \(ImageData.jpegDecodingDisabled)"))
        }
    }

    func testImageWithoutPixelsOrReason() throws {
        let image = ImageData(rawBytes: [0xFF, 0xD8], pixels: nil, format: .jpeg)
        XCTAssertThrowsError(try image.requirePixels(for: "CFA analysis")) { error in
            XCTAssertEqual(error as? AnalyzerError, .unsupportedInput("CFA analysis requires decoded pixel data, but this image has none."))
        }
        let pixels = try PixelBuffer(width: 1, height: 1, channels: 1, pixels: [7])
        XCTAssertEqual(try ImageData(rawBytes: [], pixels: pixels, format: .bmp).requirePixels(for: "ELA"), pixels)
    }
}
