import XCTest
@testable import ImageDecoding

/// The DEFLATE decompressor under the PNG decoder.
final class InflaterTests: XCTestCase {
    private func inflate(_ bytes: [UInt8], from start: Int = 0, size: Int) throws -> Inflater.Result {
        try Inflater.inflate(bytes, from: start, expectedSize: size)
    }

    private func assertCorrupt(_ bytes: [UInt8], size: Int, _ detail: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try inflate(bytes, size: size), file: file, line: line) { error in
            XCTAssertEqual(error as? PNGDecodingError, .corrupt(detail), file: file, line: line)
        }
    }

    // MARK: - Stored blocks

    func testStoredBlock() throws {
        // Final stored block: header bits 1 (final) and 00 (stored), then
        // LEN and its complement, little-endian, then the bytes themselves.
        let stream: [UInt8] = [0x01, 0x05, 0x00, 0xFA, 0xFF] + Array("hello".utf8)
        let result = try inflate(stream, size: 5)
        XCTAssertEqual(result.output, Array("hello".utf8))
        XCTAssertEqual(result.end, stream.count)
    }

    func testSeveralStoredBlocksFromAnOffset() throws {
        let stream: [UInt8] = [0xEE, 0xEE, 0x00, 0x03, 0x00, 0xFC, 0xFF, 0x61, 0x62, 0x63, 0x01, 0x02, 0x00, 0xFD, 0xFF, 0x64, 0x65, 0xAA, 0xBB]
        let result = try inflate(stream, from: 2, size: 5)
        XCTAssertEqual(result.output, Array("abcde".utf8))
        XCTAssertEqual(result.end, stream.count - 2, "the stream ends before the two trailing bytes")
    }

    func testEmptyStoredBlock() throws {
        let result = try inflate([0x01, 0x00, 0x00, 0xFF, 0xFF, 0x12], size: 0)
        XCTAssertEqual(result.output, [])
        XCTAssertEqual(result.end, 5)
    }

    func testStoredBlockWithBadLengthIsCorrupt() {
        assertCorrupt([0x01, 0x05, 0x00, 0xFB, 0xFF] + Array("hello".utf8), size: 5, "bad stored block length")
    }

    func testOutputMustBeExactlyTheExpectedSize() {
        let stream: [UInt8] = [0x01, 0x05, 0x00, 0xFA, 0xFF] + Array("hello".utf8)
        assertCorrupt(stream, size: 4, Inflater.tooMuchData)
        assertCorrupt(stream, size: 6, "the image data is shorter than the image")
    }

    func testTruncatedStreamsAreReported() {
        for stream: [UInt8] in [
            [],
            [0x01, 0x05, 0x00],
            [0x01, 0x05, 0x00, 0xFA, 0xFF, 0x68, 0x65],
            // A non-final block, then nothing.
            [0x00, 0x01, 0x00, 0xFE, 0xFF, 0x61],
        ] {
            XCTAssertThrowsError(try inflate(stream, size: 5)) { error in
                XCTAssertEqual(error as? PNGDecodingError, .truncated, "\(stream)")
            }
        }
    }

    func testReservedBlockTypeIsCorrupt() {
        // Final block of type 11.
        assertCorrupt([0x07, 0x00], size: 1, "invalid deflate block type")
    }
}
