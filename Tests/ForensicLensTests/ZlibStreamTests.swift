import XCTest
@testable import ImageDecoding

/// The zlib wrapper around the inflater: header, Adler-32 and size checks.
final class ZlibStreamTests: XCTestCase {
    /// The letters of `InflaterTests`' dynamic block, as zlib.compress
    /// frames them: header 78 DA, the block, then Adler-32 8EE499F5.
    private func stream() -> (data: [UInt8], text: [UInt8]) {
        var x = 7
        let text: [UInt8] = (0..<400).map { _ in
            x = (x * 1_103_515_245 + 12345) & 0x7FFF_FFFF
            return UInt8(0x61 + (x >> 16) & 3)
        }
        // A stored block keeps this test independent of the Huffman code.
        let block: [UInt8] = [0x01, 0x90, 0x01, 0x6F, 0xFE] + text
        return ([0x78, 0xDA] + block + [0x8E, 0xE4, 0x99, 0xF5], text)
    }

    func testWellFormedStream() throws {
        let (data, text) = stream()
        XCTAssertEqual(PNGChecksum.adler32(text), 0x8EE4_99F5)
        XCTAssertEqual(try ZlibStream.decompress(data, expectedSize: 400), text)
        XCTAssertEqual(try ZlibStream.decompress(data + [0, 0, 0], expectedSize: 400), text, "trailing bytes are ignored")
    }

    func testBadHeaderIsCorrupt() {
        let (data, _) = stream()
        for header: [UInt8] in [[0x78, 0xDB], [0x79, 0xDA], [0x88, 0x1C], [0x78, 0xE0]] {
            XCTAssertThrowsError(try ZlibStream.decompress(header + data.dropFirst(2), expectedSize: 400), "\(header)")
        }
        XCTAssertThrowsError(try ZlibStream.decompress([0x78, 0xBB] + data.dropFirst(2), expectedSize: 400)) { error in
            XCTAssertEqual(error as? PNGDecodingError, .corrupt("zlib stream needs a preset dictionary"))
        }
    }

    func testChecksumMismatchIsCorrupt() {
        var (data, _) = stream()
        data[data.count - 1] ^= 1
        XCTAssertThrowsError(try ZlibStream.decompress(data, expectedSize: 400)) { error in
            XCTAssertEqual(error as? PNGDecodingError, .corrupt("image data checksum (Adler-32) mismatch"))
        }
        // A flipped data byte is caught the same way.
        var (damaged, _) = stream()
        damaged[100] ^= 0x40
        XCTAssertThrowsError(try ZlibStream.decompress(damaged, expectedSize: 400)) { error in
            XCTAssertEqual(error as? PNGDecodingError, .corrupt("image data checksum (Adler-32) mismatch"))
        }
    }

    func testMissingChecksumIsTruncated() {
        let (data, _) = stream()
        for drop in 1...4 {
            XCTAssertThrowsError(try ZlibStream.decompress(Array(data.dropLast(drop)), expectedSize: 400)) { error in
                XCTAssertEqual(error as? PNGDecodingError, .truncated)
            }
        }
        XCTAssertThrowsError(try ZlibStream.decompress([0x78], expectedSize: 400)) { error in
            XCTAssertEqual(error as? PNGDecodingError, .truncated)
        }
    }
}
