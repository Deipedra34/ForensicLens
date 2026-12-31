import XCTest
import ImageDecoding

/// `JPEGDecoder.structure` reads how a JPEG is coded from its frame header.
final class JPEGStructureTests: XCTestCase {
    private func structure(_ name: String) throws -> JPEGDecoder.Structure {
        try JPEGDecoder.structure([UInt8](Data(contentsOf: JPEGReferenceTests.directory.appendingPathComponent(name))))
    }

    func testSubsamplingAndProgressiveCodingAreRead() throws {
        let expected: [(String, String?, Bool)] = [
            ("color-444-q90.jpg", "4:4:4", false),
            ("color-422-q90.jpg", "4:2:2", false),
            ("color-420-q90.jpg", "4:2:0", false),
            ("sampling-440.jpg", "4:4:0", false),
            ("sampling-411.jpg", "4:1:1", false),
            ("color-420-progressive.jpg", "4:2:0", true),
            ("gray-progressive.jpg", nil, true),
            ("gray-q85.jpg", nil, false),
        ]
        for (name, subsampling, progressive) in expected {
            let structure = try structure(name)
            XCTAssertEqual(structure.chromaSubsampling, subsampling, name)
            XCTAssertEqual(structure.progressive, progressive, name)
        }
        let color = try structure("color-420-q90.jpg")
        XCTAssertEqual(color.width, 37)
        XCTAssertEqual(color.height, 29)
        XCTAssertEqual(color.samplingDescription, "2x2,1x1,1x1")
        XCTAssertEqual(try structure("gray-q85.jpg").samplingFactors.count, 1)
    }

    func testLayoutsWithoutACommonNameAreDescribedByTheirFactors() {
        let mixed = JPEGDecoder.Structure(width: 8, height: 8, progressive: false, samplingFactors: [
            .init(horizontal: 2, vertical: 2), .init(horizontal: 1, vertical: 1), .init(horizontal: 2, vertical: 1),
        ])
        XCTAssertNil(mixed.chromaSubsampling)
        XCTAssertEqual(mixed.samplingDescription, "2x2,1x1,2x1")
    }

    func testUnsupportedAndDamagedFilesThrow() throws {
        let cmyk = [UInt8](try Data(contentsOf: JPEGReferenceTests.directory.appendingPathComponent("unsupported/cmyk.jpg")))
        XCTAssertThrowsError(try JPEGDecoder.structure(cmyk))
        XCTAssertThrowsError(try JPEGDecoder.structure([0x89, 0x50, 0x4E, 0x47]))
        let jpeg = [UInt8](try Data(contentsOf: JPEGReferenceTests.directory.appendingPathComponent("color-420-q90.jpg")))
        XCTAssertThrowsError(try JPEGDecoder.structure(Array(jpeg.prefix(40))))
    }
}
