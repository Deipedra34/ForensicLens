import XCTest
@testable import ImageDecoding

/// Known-answer tests for the PNG checksums, against zlib's values.
final class PNGChecksumTests: XCTestCase {
    func testCRC32() {
        XCTAssertEqual(PNGChecksum.crc32(Array("123456789".utf8)), 0xCBF4_3926)
        XCTAssertEqual(PNGChecksum.crc32(Array("IEND".utf8)), 0xAE42_6082, "the CRC every PNG ends with")
        XCTAssertEqual(PNGChecksum.crc32([UInt8]()), 0)
        let long: [UInt8] = (0..<40).flatMap { _ in (0...255).map { UInt8($0) } }
        XCTAssertEqual(PNGChecksum.crc32(long), 0xBBCE_3B9D)
        XCTAssertEqual(PNGChecksum.crc32(long[0..<long.count]), 0xBBCE_3B9D, "slices give the same result")
    }

    func testAdler32() {
        XCTAssertEqual(PNGChecksum.adler32(Array("Wikipedia".utf8)), 0x11E6_0398)
        XCTAssertEqual(PNGChecksum.adler32([]), 1)
        // Long enough to need several modulo reductions, with the largest
        // byte value, which is where an overflow would show.
        XCTAssertEqual(PNGChecksum.adler32([UInt8](repeating: 0xFF, count: 100_000)), 0x149A_302C)
    }
}
