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

    // MARK: - Dynamic Huffman codes

    /// 400 letters a-d from a fixed linear congruential sequence.
    private var dynamicText: [UInt8] {
        var x = 7
        return (0..<400).map { _ in
            x = (x * 1_103_515_245 + 12345) & 0x7FFF_FFFF
            return UInt8(0x61 + (x >> 16) & 3)
        }
    }

    /// `dynamicText` compressed by zlib at level 9: one dynamic block.
    private let dynamicStream: [UInt8] = [
        0x2D, 0x90, 0x01, 0x02, 0x80, 0x30, 0x08, 0x02, 0xDF, 0x0A, 0xF2, 0xFF, 0x37, 0xC4, 0xB1, 0xAA, 0x6D, 0xA9, 0x80, 0x38,
        0x9D, 0x2E, 0xBE, 0xB3, 0x9D, 0xEE, 0x7D, 0x4F, 0x4A, 0xCE, 0x5A, 0xF6, 0x1A, 0x26, 0x6A, 0xEA, 0xB4, 0xA0, 0xC0, 0x98,
        0x52, 0x04, 0x5A, 0xEA, 0xD7, 0xFF, 0xEE, 0xAD, 0x77, 0xB5, 0x98, 0x25, 0x5D, 0x59, 0xB0, 0x64, 0x8B, 0x80, 0x27, 0x54,
        0x83, 0x4E, 0xC0, 0x87, 0x8E, 0x8D, 0x03, 0xEB, 0xE8, 0x59, 0x18, 0x41, 0xAB, 0x7E, 0x7D, 0x1B, 0xBF, 0xD2, 0xEF, 0x00,
        0x93, 0xAD, 0x99, 0x0C, 0xCD, 0xB5, 0x63, 0x3A, 0xD8, 0x9E, 0x67, 0x10, 0xE5, 0x3E, 0xA1, 0xB9, 0x3C, 0xCE, 0x49, 0xF5,
        0xF9, 0xE9, 0xFD, 0xE9, 0x78, 0x4C, 0x56, 0x52, 0x8B, 0x23, 0x19, 0xE3, 0x48, 0x83, 0x16, 0xD2, 0x1B, 0x69, 0x36, 0xCD,
        0xB4, 0xC1, 0xE1, 0x04, 0x98, 0x36, 0x6F, 0xE1, 0x37, 0xF3, 0x7E, 0x1B, 0x44, 0x53, 0x1F, 0x60, 0x3D, 0x48, 0xCF, 0x25,
        0xB7, 0xF1, 0xE6, 0xF1, 0x7F, 0x97, 0xB7, 0x5B, 0x9F, 0x47, 0xAC, 0x95, 0xFA, 0x01,
    ]

    func testDynamicHuffmanBlockFromZlib() throws {
        XCTAssertEqual(Array(dynamicText.prefix(5)), Array("acacd".utf8), "the generator matches the one the stream was made from")
        let result = try inflate(dynamicStream, size: 400)
        XCTAssertEqual(result.output, dynamicText)
        XCTAssertEqual(result.end, dynamicStream.count)
    }

    func testTruncatedDynamicBlockIsReported() {
        for length in [1, 3, 20, dynamicStream.count - 1] {
            XCTAssertThrowsError(try inflate(Array(dynamicStream.prefix(length)), size: 400), "\(length) bytes")
        }
    }

    /// A dynamic block header with the default counts (257 literal/length
    /// codes, 1 distance code, 4 code length codes), the given lengths for
    /// code length symbols 16, 17, 18 and 0, then `body`.
    private func dynamicBlock(codeLengths: [Int], body: (inout DeflateBitWriter) -> Void) -> [UInt8] {
        var writer = DeflateBitWriter()
        writer.write(1, bits: 1)
        writer.write(2, bits: 2)
        writer.write(0, bits: 5)
        writer.write(0, bits: 5)
        writer.write(0, bits: 4)
        for length in codeLengths { writer.write(length, bits: 3) }
        body(&writer)
        return writer.bytes
    }

    func testBadDynamicHeadersAreCorrupt() {
        assertCorrupt(dynamicBlock(codeLengths: [1, 1, 1, 1]) { _ in }, size: 1, "over-subscribed Huffman code")
        assertCorrupt(dynamicBlock(codeLengths: [1, 0, 0, 0]) { _ in }, size: 1, "incomplete Huffman code")
        // Symbol 0 is code 0 and symbol 16 (repeat the previous length) code 1.
        assertCorrupt(dynamicBlock(codeLengths: [1, 0, 0, 1]) { $0.writeCode(1, length: 1) }, size: 1,
                      "a repeated code length with nothing before it")
        // Symbol 0 is code 0 and symbol 18 (11-138 zeros) code 1: 138 + 120
        // zeros leave every literal/length code, end of block included, unused.
        assertCorrupt(dynamicBlock(codeLengths: [0, 0, 1, 1]) {
            $0.writeCode(1, length: 1)
            $0.write(127, bits: 7)
            $0.writeCode(1, length: 1)
            $0.write(109, bits: 7)
        }, size: 1, "no end-of-block code")
        assertCorrupt(dynamicBlock(codeLengths: [0, 0, 1, 1]) {
            $0.writeCode(1, length: 1)
            $0.write(127, bits: 7)
            $0.writeCode(1, length: 1)
            $0.write(127, bits: 7)
        }, size: 1, "code lengths overrun their count")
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
