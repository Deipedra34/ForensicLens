import XCTest
@testable import ImageDecoding
@testable import ForensicLens

/// EXIF in a PNG `eXIf` chunk goes through the same `ExifReader`, metadata
/// analysis and thumbnail check as JPEG, HEIF and WebP EXIF.
final class PNGMetadataTests: XCTestCase {
    private let tiff = Fixtures.cameraExifTIFF(make: "PhoneMaker")

    /// A 1x1 gray PNG with `chunks` placed before (or after) its image data.
    private func png(before: [[UInt8]] = [], after: [[UInt8]] = []) -> [UInt8] {
        var bytes = TestPNGEncoder.file(header: TestPNGEncoder.header(width: 1, height: 1, colorType: 0), before: before, raw: [0, 128])
        let iend = TestPNGEncoder.chunk("IEND", [])
        bytes.removeLast(iend.count)
        for chunk in after { bytes += chunk }
        return bytes + iend
    }

    func testExifChunkIsFound() throws {
        let bytes = png(before: [TestPNGEncoder.chunk("eXIf", tiff)])
        XCTAssertEqual(ContainerMetadata.exifTIFF(in: bytes), tiff)
        XCTAssertEqual(ExifReader.read(from: bytes)?.make, "PhoneMaker")
        XCTAssertTrue(ImageFormat.png.canCarryEXIF)
        // The pixels still decode around the metadata.
        XCTAssertEqual(try ImageData.load(bytes).pixels?.pixels, [128])
    }

    func testExifAfterTheImageDataOrBehindAMarkerIsFound() {
        XCTAssertEqual(ContainerMetadata.exifTIFF(in: png(after: [TestPNGEncoder.chunk("eXIf", tiff)])), tiff)
        XCTAssertEqual(ContainerMetadata.exifTIFF(in: png(before: [TestPNGEncoder.chunk("eXIf", Array("Exif\0\0".utf8) + tiff)])), tiff)
    }

    func testDamagedExifChunksAreIgnored() {
        var badCRC = TestPNGEncoder.chunk("eXIf", tiff)
        badCRC[badCRC.count - 1] ^= 0x01
        XCTAssertNil(ContainerMetadata.exifTIFF(in: png(before: [badCRC])), "CRC mismatch")
        XCTAssertNil(ContainerMetadata.exifTIFF(in: png(before: [TestPNGEncoder.chunk("eXIf", [UInt8](repeating: 0x20, count: 40))])), "not TIFF data")
        XCTAssertNil(ContainerMetadata.exifTIFF(in: png()), "no eXIf chunk")
        let bytes = png(after: [TestPNGEncoder.chunk("eXIf", tiff)])
        XCTAssertNil(ContainerMetadata.exifTIFF(in: Array(bytes.prefix(bytes.count - 20))), "chunk cut short")
        XCTAssertNil(ContainerMetadata.exifTIFF(in: png(after: [TestPNGEncoder.chunk("IEND", []), TestPNGEncoder.chunk("eXIf", tiff)])), "after IEND")
    }

    func testEditingSoftwareInPNGExifIsFlagged() throws {
        let edited = Fixtures.cameraExifTIFF(software: "Adobe Photoshop 25.0")
        let image = try ImageData.load(png(before: [TestPNGEncoder.chunk("eXIf", edited)]))
        let finding = try MetadataAnalyzer().analyze(image, config: .default)
        XCTAssertGreaterThan(finding.score, 0)
        XCTAssertTrue(finding.indicators.contains { $0.message.contains("Adobe Photoshop 25.0") }, "\(finding.indicators)")
    }

    func testMissingExifInPNGIsNeverSuspicious() throws {
        var config = ForensicLensConfig.default
        config.metadata.flagMissingExif = true
        let finding = try MetadataAnalyzer().analyze(ImageData.load(png()), config: config)
        XCTAssertEqual(finding.score, 0)
        XCTAssertTrue(finding.summary.contains("PNG"), finding.summary)
    }

    func testThumbnailCheckReadsPNGExif() throws {
        let image = try ImageData.load(png(before: [TestPNGEncoder.chunk("eXIf", tiff)]))
        let finding = try ThumbnailConsistencyAnalyzer().analyze(image, config: .default)
        XCTAssertEqual(finding.score, 0)
        XCTAssertTrue(finding.summary.contains("no embedded EXIF thumbnail"), finding.summary)
    }
}
