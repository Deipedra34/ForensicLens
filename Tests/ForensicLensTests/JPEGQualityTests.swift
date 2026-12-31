import XCTest
@testable import ImageDecoding

/// `JPEGQuality` reads back the quality libjpeg was given, from the
/// reference fixtures (written by Pillow, which uses libjpeg's tables).
final class JPEGQualityTests: XCTestCase {
    private func fixture(_ name: String) throws -> [UInt8] {
        [UInt8](try Data(contentsOf: JPEGReferenceTests.directory.appendingPathComponent(name)))
    }

    func testTheQualityAFixtureWasSavedAtIsReadBack() throws {
        let expected = ["color-420-q90.jpg": 90, "color-420-q50.jpg": 50, "gray-q85.jpg": 85,
                        "color-420-progressive.jpg": 90, "multiscan-420.jpg": 85, "color-420-optimized-huffman.jpg": 75]
        for (name, quality) in expected {
            let estimate = try XCTUnwrap(JPEGQuality.estimate(in: fixture(name)), name)
            XCTAssertEqual(estimate, JPEGQuality.Estimate(quality: quality, isStandardTable: true), name)
        }
        XCTAssertEqual(try ImageData.load(fixture("color-420-q50.jpg")).jpegQualityEstimate?.quality, 50)
    }

    func testEveryIJGQualityRoundTrips() {
        for quality in 1...100 {
            let estimate = JPEGQuality.estimate(forLuminanceTable: JPEGQuality.ijgTable(quality: quality))
            // At the top end several qualities give the same table; the
            // highest of them is reported.
            let table = JPEGQuality.ijgTable(quality: quality)
            let highestSame = (quality...100).last { JPEGQuality.ijgTable(quality: $0) == table }
            XCTAssertEqual(estimate, JPEGQuality.Estimate(quality: highestSame ?? quality, isStandardTable: true), "quality \(quality)")
        }
    }

    func testACustomTableGetsTheNearestQuality() throws {
        var table = JPEGQuality.ijgTable(quality: 80)
        table[0] += 1
        table[63] -= 2
        XCTAssertEqual(JPEGQuality.estimate(forLuminanceTable: table), JPEGQuality.Estimate(quality: 80, isStandardTable: false))
    }

    func testSixteenBitTablesAreRead() throws {
        let table = JPEGQuality.ijgTable(quality: 30)
        var zigzagOrder = [Int](repeating: 0, count: 64)
        for k in 0..<64 { zigzagOrder[k] = table[JPEGQuality.zigzag[k]] }
        var dqt: [UInt8] = [0x10]
        for value in zigzagOrder { dqt += [UInt8(value >> 8), UInt8(value & 0xFF)] }
        let bytes: [UInt8] = [0xFF, 0xD8, 0xFF, 0xDB, UInt8((dqt.count + 2) >> 8), UInt8((dqt.count + 2) & 0xFF)] + dqt + [0xFF, 0xD9]
        XCTAssertEqual(JPEGQuality.estimate(in: bytes)?.quality, 30)
    }

    func testMalformedOrMissingTablesGiveNil() throws {
        let bytes = try fixture("color-420-q90.jpg")
        for length in [0, 2, 3, 10, 30] {
            XCTAssertNil(JPEGQuality.estimate(in: Array(bytes.prefix(length))), "prefix \(length)")
        }
        XCTAssertNil(JPEGQuality.estimate(in: [0x89, 0x50, 0x4E, 0x47]))
        // A DQT segment whose length runs past the end of the file.
        XCTAssertNil(JPEGQuality.estimate(in: [0xFF, 0xD8, 0xFF, 0xDB, 0x00, 0x43, 0x00, 1, 2, 3]))
        // An image whose header ends before its tables.
        XCTAssertNil(JPEGQuality.estimate(in: [0xFF, 0xD8, 0xFF, 0xD9]))
    }
}
