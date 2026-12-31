import XCTest
@testable import ImageDecoding

/// The PNG decoder's structural checks: signature, chunks, CRCs and IHDR.
final class PNGDecoderTests: XCTestCase {
    /// A 2x1 RGB image, unfiltered.
    private let rgbRows: [UInt8] = [0, 10, 20, 30, 40, 50, 60]

    private func assertError(_ bytes: [UInt8], _ expected: PNGDecodingError, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try PNGDecoder.readChunks(bytes), file: file, line: line) { error in
            XCTAssertEqual(error as? PNGDecodingError, expected, file: file, line: line)
        }
    }

    // MARK: - Header

    func testHeaderIsRead() throws {
        let png = TestPNGEncoder.file(header: TestPNGEncoder.header(width: 2, height: 1), raw: rgbRows)
        XCTAssertEqual(try PNGDecoder.header(png), PNGDecoder.Header(width: 2, height: 1, bitDepth: 8, colorType: 2, interlaced: false))
        let interlaced = TestPNGEncoder.header(width: 300, height: 200, bitDepth: 16, colorType: 6, interlaced: true)
        XCTAssertEqual(try PNGDecoder.header(PNGDecoder.signature + interlaced),
                       PNGDecoder.Header(width: 300, height: 200, bitDepth: 16, colorType: 6, interlaced: true))
    }

    func testMissingSignatureIsNotPNG() {
        XCTAssertThrowsError(try PNGDecoder.header([0x89, 0x50, 0x4E, 0x47])) { XCTAssertEqual($0 as? PNGDecodingError, .notPNG) }
        XCTAssertThrowsError(try PNGDecoder.header(Array("GIF89a..".utf8))) { XCTAssertEqual($0 as? PNGDecodingError, .notPNG) }
    }

    func testInvalidHeaderFieldsAreCorrupt() {
        let cases: [([UInt8], String)] = [
            (TestPNGEncoder.header(width: 0, height: 1), "image size 0x1"),
            (TestPNGEncoder.header(width: 1, height: 0x8000_0000), "image size 1x2147483648"),
            (TestPNGEncoder.header(width: 1, height: 1, colorType: 5), "color type 5"),
            (TestPNGEncoder.header(width: 1, height: 1, bitDepth: 16, colorType: 3), "bit depth 16 for color type 3"),
            (TestPNGEncoder.header(width: 1, height: 1, bitDepth: 4, colorType: 2), "bit depth 4 for color type 2"),
            (TestPNGEncoder.header(width: 1, height: 1, bitDepth: 3, colorType: 0), "bit depth 3 for color type 0"),
            (TestPNGEncoder.chunk("IHDR", TestPNGEncoder.bigEndian32(1) + TestPNGEncoder.bigEndian32(1) + [8, 2, 1, 0, 0]), "compression method 1"),
            (TestPNGEncoder.chunk("IHDR", TestPNGEncoder.bigEndian32(1) + TestPNGEncoder.bigEndian32(1) + [8, 2, 0, 1, 0]), "filter method 1"),
            (TestPNGEncoder.chunk("IHDR", TestPNGEncoder.bigEndian32(1) + TestPNGEncoder.bigEndian32(1) + [8, 2, 0, 0, 2]), "interlace method 2"),
            (TestPNGEncoder.chunk("IHDR", TestPNGEncoder.bigEndian32(1) + TestPNGEncoder.bigEndian32(1) + [8, 2, 0, 0]), "an IHDR chunk of 12 bytes"),
        ]
        for (header, detail) in cases {
            XCTAssertThrowsError(try PNGDecoder.header(PNGDecoder.signature + header), detail) { error in
                XCTAssertEqual(error as? PNGDecodingError, .corrupt(detail))
            }
        }
    }

    func testOversizedImageIsRefusedFromItsHeader() {
        // 65536 x 65536: four billion pixels, declared in 33 bytes.
        XCTAssertThrowsError(try PNGDecoder.header(PNGDecoder.signature + TestPNGEncoder.header(width: 65536, height: 65536))) { error in
            XCTAssertEqual(error as? PNGDecodingError, .unsupported("more than \(DecodingLimits.maximumPixelCount) pixels"))
        }
    }

    // MARK: - Chunks

    func testImageDataIsCollectedAcrossIDATChunks() throws {
        let header = TestPNGEncoder.header(width: 2, height: 1)
        let whole = try PNGDecoder.readChunks(TestPNGEncoder.file(header: header, raw: rgbRows))
        let split = try PNGDecoder.readChunks(TestPNGEncoder.file(header: header, raw: rgbRows, idatSize: 3))
        XCTAssertEqual(whole.compressedData, TestPNGEncoder.zlib(rgbRows))
        XCTAssertEqual(split.compressedData, whole.compressedData)
        XCTAssertNil(whole.palette)
    }

    func testChecksumsAreVerified() {
        var png = TestPNGEncoder.file(header: TestPNGEncoder.header(width: 2, height: 1), raw: rgbRows)
        png[8 + 8 + 13] ^= 1 // IHDR's CRC
        assertError(png, .corrupt("CRC mismatch in the IHDR chunk"))
        XCTAssertThrowsError(try PNGDecoder.header(png))

        var data = TestPNGEncoder.file(header: TestPNGEncoder.header(width: 2, height: 1), raw: rgbRows)
        data[8 + 25 + 8] ^= 1 // first byte of IDAT's data
        assertError(data, .corrupt("CRC mismatch in the IDAT chunk"))
    }

    func testAncillaryChunkWithBadChecksumIsSkipped() throws {
        var text = TestPNGEncoder.chunk("tEXt", Array("Comment\0hello".utf8))
        text[text.count - 1] ^= 1
        let png = TestPNGEncoder.file(header: TestPNGEncoder.header(width: 2, height: 1), before: [text], raw: rgbRows)
        XCTAssertEqual(try PNGDecoder.readChunks(png).compressedData, TestPNGEncoder.zlib(rgbRows))
    }

    func testChunkOrderIsChecked() {
        let header = TestPNGEncoder.header(width: 2, height: 1)
        let idat = TestPNGEncoder.chunk("IDAT", TestPNGEncoder.zlib(rgbRows))
        let end = TestPNGEncoder.chunk("IEND", [])
        let text = TestPNGEncoder.chunk("tEXt", Array("a\0b".utf8))

        assertError(PNGDecoder.signature + idat + header + end, .corrupt("the first chunk isn't IHDR"))
        assertError(PNGDecoder.signature + header + header + idat + end, .corrupt("more than one IHDR chunk"))
        assertError(PNGDecoder.signature + header + idat + text + idat + end, .corrupt("IDAT chunks that aren't consecutive"))
        assertError(PNGDecoder.signature + header + text + end, .corrupt("no image data"))
        assertError(PNGDecoder.signature + header + idat, .truncated)
        assertError(PNGDecoder.signature + header + TestPNGEncoder.chunk("ABCD", []) + idat + end, .unsupported("unknown critical chunk ABCD"))
        assertError(PNGDecoder.signature + header + TestPNGEncoder.chunk("IH1R", []) + idat + end, .corrupt("a chunk type that isn't four letters"))
        // Unknown ancillary chunks are fine.
        XCTAssertNoThrow(try PNGDecoder.readChunks(PNGDecoder.signature + header + TestPNGEncoder.chunk("abCD", [1]) + idat + end))
    }

    func testPaletteIsChecked() throws {
        let palette: [UInt8] = [255, 0, 0, 0, 0, 255]
        let indexed = TestPNGEncoder.header(width: 2, height: 1, colorType: 3)
        let rows: [UInt8] = [0, 0, 1]
        XCTAssertEqual(try PNGDecoder.readChunks(TestPNGEncoder.file(header: indexed, palette: palette, raw: rows)).palette, palette)

        assertError(TestPNGEncoder.file(header: indexed, raw: rows), .corrupt("a palette image without a PLTE chunk"))
        assertError(TestPNGEncoder.file(header: indexed, palette: [1, 2, 3, 4], raw: rows), .corrupt("a PLTE chunk of 4 bytes"))
        assertError(TestPNGEncoder.file(header: indexed, palette: [UInt8](repeating: 9, count: 3 * 257), raw: rows),
                    .corrupt("a PLTE chunk of 771 bytes"))
        assertError(TestPNGEncoder.file(header: TestPNGEncoder.header(width: 2, height: 1, colorType: 0), palette: palette, raw: rows),
                    .corrupt("a PLTE chunk in a grayscale image"))
        let late = PNGDecoder.signature + indexed + TestPNGEncoder.chunk("IDAT", TestPNGEncoder.zlib(rows))
            + TestPNGEncoder.chunk("PLTE", palette) + TestPNGEncoder.chunk("IEND", [])
        assertError(late, .corrupt("a misplaced PLTE chunk"))
        // RGB images may carry a suggested palette; it's ignored.
        XCTAssertNoThrow(try PNGDecoder.readChunks(TestPNGEncoder.file(header: TestPNGEncoder.header(width: 2, height: 1), palette: palette, raw: rgbRows)))
    }

    func testTruncationAnywhereIsAnError() {
        let png = TestPNGEncoder.file(header: TestPNGEncoder.header(width: 2, height: 1), raw: rgbRows)
        for length in 0..<png.count {
            XCTAssertThrowsError(try PNGDecoder.readChunks(Array(png.prefix(length))), "\(length) bytes")
        }
        XCTAssertNoThrow(try PNGDecoder.readChunks(png))
    }
}
