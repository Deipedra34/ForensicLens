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

    // MARK: - Fixed Huffman codes

    /// 136 bytes of text and binary, compressed by zlib with Z_FIXED.
    private let fixedText = Array("ForensicLens ForensicLens ForensicLens! ".utf8) + Array("ForensicLens ForensicLens ForensicLens! ".utf8)
        + Array("ForensicLens ForensicLens ForensicLens! ".utf8) + (0..<16).map { UInt8($0 * 17) }
    private let fixedStream: [UInt8] = [
        0x73, 0xCB, 0x2F, 0x4A, 0xCD, 0x2B, 0xCE, 0x4C, 0xF6, 0x01, 0x92, 0x0A, 0x6E, 0xB8, 0x38, 0x8A, 0xB8, 0xA5, 0xC8, 0x54,
        0xC7, 0x20, 0xA8, 0x64, 0xEC, 0x12, 0x9A, 0x56, 0xDE, 0x31, 0x73, 0xD5, 0xEE, 0x33, 0x77, 0xDF, 0xFD, 0x07, 0x00,
    ]

    func testFixedHuffmanBlockFromZlib() throws {
        let result = try inflate(fixedStream, size: fixedText.count)
        XCTAssertEqual(result.output, fixedText)
        XCTAssertEqual(result.end, fixedStream.count)
    }

    func testOverlappingBackReference() throws {
        var writer = DeflateBitWriter()
        writer.write(1, bits: 1)
        writer.write(1, bits: 2)
        writer.fixedLiteral(0x61)
        writer.fixedLiteral(0x62)
        writer.fixedLiteral(258) // length 4
        writer.writeCode(1, length: 5) // distance 2
        writer.fixedLiteral(256)
        XCTAssertEqual(try inflate(writer.bytes, size: 6).output, Array("ababab".utf8))
    }

    func testBadBackReferencesAreCorrupt() {
        func stream(length: Int, distanceCode: Int) -> [UInt8] {
            var writer = DeflateBitWriter()
            writer.write(1, bits: 1)
            writer.write(1, bits: 2)
            writer.fixedLiteral(0x61)
            writer.fixedLiteral(length)
            writer.writeCode(distanceCode, length: 5)
            writer.fixedLiteral(256)
            return writer.bytes
        }
        assertCorrupt(stream(length: 257, distanceCode: 1), size: 4, "a back-reference reaches before the start of the data")
        assertCorrupt(stream(length: 257, distanceCode: 30), size: 4, "invalid distance code")
        assertCorrupt(stream(length: 286, distanceCode: 0), size: 4, "invalid length code")
    }

    /// A few hundred kilobytes of 258-byte runs that would inflate to 25 MB
    /// stop at the expected size, without the output growing past it.
    func testDecompressionBombStopsAtTheExpectedSize() throws {
        var writer = DeflateBitWriter()
        writer.write(1, bits: 1)
        writer.write(1, bits: 2)
        writer.fixedLiteral(0)
        for _ in 0..<100_000 {
            writer.fixedLiteral(285) // length 258
            writer.writeCode(0, length: 5) // distance 1
        }
        writer.fixedLiteral(256)
        assertCorrupt(writer.bytes, size: 64 * 1024, Inflater.tooMuchData)
        XCTAssertEqual(try inflate(writer.bytes, size: 1 + 258 * 100_000).output.count, 1 + 258 * 100_000)
    }
}

/// Writes a DEFLATE bit stream by hand, for streams zlib wouldn't produce.
struct DeflateBitWriter {
    private(set) var bytes: [UInt8] = []
    private var bitCount = 0

    /// `value`'s low `bits` bits, least significant first (header fields
    /// and extra bits).
    mutating func write(_ value: Int, bits: Int) {
        for bit in 0..<bits { append((value >> bit) & 1) }
    }

    /// A Huffman code, most significant bit first.
    mutating func writeCode(_ code: Int, length: Int) {
        for bit in stride(from: length - 1, through: 0, by: -1) { append((code >> bit) & 1) }
    }

    /// A literal/length symbol in the fixed code of RFC 1951 3.2.6.
    mutating func fixedLiteral(_ symbol: Int) {
        switch symbol {
        case 0...143: writeCode(0x30 + symbol, length: 8)
        case 144...255: writeCode(0x190 + symbol - 144, length: 9)
        case 256...279: writeCode(symbol - 256, length: 7)
        default: writeCode(0xC0 + symbol - 280, length: 8)
        }
    }

    private mutating func append(_ bit: Int) {
        if bitCount % 8 == 0 { bytes.append(0) }
        if bit != 0 { bytes[bytes.count - 1] |= UInt8(1 << (bitCount % 8)) }
        bitCount += 1
    }
}
