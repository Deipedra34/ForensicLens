import XCTest
@testable import ImageDecoding

/// The PNG decoder: signature, chunks, CRCs and IHDR, then the pixels of
/// every color type and bit depth.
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

    // MARK: - Pixels

    /// Packs samples (each below 2^depth) into a row's bytes: low depths
    /// most significant bits first, 16-bit samples big-endian.
    private func pack(_ samples: [Int], depth: Int) -> [UInt8] {
        if depth == 16 { return samples.flatMap { [UInt8($0 >> 8), UInt8($0 & 0xFF)] } }
        if depth == 8 { return samples.map { UInt8($0) } }
        var bytes = [UInt8](repeating: 0, count: (samples.count * depth + 7) / 8)
        for (index, sample) in samples.enumerated() {
            let bit = index * depth
            bytes[bit / 8] |= UInt8(sample << (8 - depth - bit % 8))
        }
        return bytes
    }

    /// Decodes an unfiltered image whose rows hold `rows`' samples.
    private func decode(width: Int, depth: Int, colorType: Int, rows: [[Int]], palette: [UInt8]? = nil) throws -> PixelBuffer {
        let raw: [UInt8] = rows.flatMap { [0] + pack($0, depth: depth) }
        let header = TestPNGEncoder.header(width: width, height: rows.count, bitDepth: depth, colorType: colorType)
        return try PNGDecoder.decode(TestPNGEncoder.file(header: header, palette: palette, raw: raw))
    }

    func testGrayscaleAtEveryDepth() throws {
        for (depth, scale) in [(1, 255), (2, 85), (4, 17), (8, 1)] {
            // 11 pixels: the last byte of a low-depth row is partly padding.
            let samples = (0..<11).map { $0 % (1 << depth) }
            let image = try decode(width: 11, depth: depth, colorType: 0, rows: [samples, samples.reversed()])
            XCTAssertEqual(image.channels, 1)
            XCTAssertEqual(image.pixels, (samples + samples.reversed()).map { UInt8($0 * scale) }, "depth \(depth)")
        }
        let image = try decode(width: 5, depth: 16, colorType: 0, rows: [[0x0000, 0x00FF, 0x1234, 0xFF01, 0xFFFF]])
        XCTAssertEqual(image.pixels, [0x00, 0x00, 0x12, 0xFF, 0xFF], "16-bit samples keep their high byte")
    }

    func testColorAndAlphaTypes() throws {
        let rgb = try decode(width: 2, depth: 8, colorType: 2, rows: [[1, 2, 3, 4, 5, 6]])
        XCTAssertEqual(rgb.channels, 3)
        XCTAssertEqual(rgb.pixels, [1, 2, 3, 4, 5, 6])
        let rgb16 = try decode(width: 2, depth: 16, colorType: 2, rows: [[0x0102, 0x0304, 0x0506, 0xFFFF, 0x8000, 0x7FFF]])
        XCTAssertEqual(rgb16.pixels, [1, 3, 5, 255, 128, 127])

        // Alpha is dropped, leaving the stored color.
        let rgba = try decode(width: 2, depth: 8, colorType: 6, rows: [[1, 2, 3, 0, 4, 5, 6, 255]])
        XCTAssertEqual(rgba.channels, 3)
        XCTAssertEqual(rgba.pixels, [1, 2, 3, 4, 5, 6])
        let rgba16 = try decode(width: 1, depth: 16, colorType: 6, rows: [[0x1122, 0x3344, 0x5566, 0x7788]])
        XCTAssertEqual(rgba16.pixels, [0x11, 0x33, 0x55])
        let grayAlpha = try decode(width: 3, depth: 8, colorType: 4, rows: [[10, 0, 20, 128, 30, 255]])
        XCTAssertEqual(grayAlpha.channels, 1)
        XCTAssertEqual(grayAlpha.pixels, [10, 20, 30])
        let grayAlpha16 = try decode(width: 2, depth: 16, colorType: 4, rows: [[0xAB00, 0xFFFF, 0x0101, 0]])
        XCTAssertEqual(grayAlpha16.pixels, [0xAB, 0x01])
    }

    func testPaletteAtEveryDepth() throws {
        let palette: [UInt8] = [255, 0, 0, 0, 255, 0, 0, 0, 255]
        for depth in [1, 2, 4, 8] {
            // Index 1 at depth 1; 0...2 and one past the palette above that.
            let indices = depth == 1 ? [0, 1, 1, 0, 1] : [0, 1, 2, 3, 2]
            let image = try decode(width: 5, depth: depth, colorType: 3, rows: [indices], palette: palette)
            XCTAssertEqual(image.channels, 3)
            let expected: [UInt8] = indices.flatMap { $0 < 3 ? Array(palette[($0 * 3)..<($0 * 3 + 3)]) : [0, 0, 0] }
            XCTAssertEqual(image.pixels, expected, "depth \(depth): entries past the palette read as black")
        }
    }

    func testFilteredRowsAreReversed() throws {
        // Two RGB rows: Sub ((10,20,30) then +5 each), then Up (+1 each).
        let raw: [UInt8] = [1, 10, 20, 30, 5, 5, 5, 2, 1, 1, 1, 1, 1, 1]
        let png = TestPNGEncoder.file(header: TestPNGEncoder.header(width: 2, height: 2), raw: raw)
        XCTAssertEqual(try PNGDecoder.decode(png).pixels, [10, 20, 30, 15, 25, 35, 11, 21, 31, 16, 26, 36])
    }

    func testImageDataMustMatchTheHeader() {
        let header = TestPNGEncoder.header(width: 2, height: 1)
        XCTAssertThrowsError(try PNGDecoder.decode(TestPNGEncoder.file(header: header, raw: Array(rgbRows.dropLast())))) { error in
            XCTAssertEqual(error as? PNGDecodingError, .corrupt("the image data is shorter than the image"))
        }
        XCTAssertThrowsError(try PNGDecoder.decode(TestPNGEncoder.file(header: header, raw: rgbRows + [0]))) { error in
            XCTAssertEqual(error as? PNGDecodingError, .corrupt(Inflater.tooMuchData))
        }
        XCTAssertThrowsError(try PNGDecoder.decode(TestPNGEncoder.file(header: header, raw: [9, 1, 2, 3, 4, 5, 6]))) { error in
            XCTAssertEqual(error as? PNGDecodingError, .corrupt("filter type 9"))
        }
    }

    /// Adam7's passes, as the specification tabulates them: first column,
    /// first row, column step, row step.
    private let adam7 = [(0, 0, 8, 8), (4, 0, 8, 8), (0, 4, 4, 8), (2, 0, 4, 4), (0, 2, 2, 4), (1, 0, 2, 2), (0, 1, 1, 2)]

    /// The raw image data of an interlaced image whose sample `c` at
    /// (`x`, `y`) is `sample(x, y, c)`: each non-empty pass's rows,
    /// unfiltered, one after the other.
    private func interlacedData(width: Int, height: Int, depth: Int, samplesPerPixel: Int, _ sample: (Int, Int, Int) -> Int) -> [UInt8] {
        var raw: [UInt8] = []
        for (x0, y0, stepX, stepY) in adam7 {
            let columns = Array(stride(from: x0, to: width, by: stepX))
            guard !columns.isEmpty else { continue }
            for y in stride(from: y0, to: height, by: stepY) {
                raw += [0] + pack(columns.flatMap { x in (0..<samplesPerPixel).map { sample(x, y, $0) } }, depth: depth)
            }
        }
        return raw
    }

    func testAdam7InterlacedImages() throws {
        // Sizes below, at and past one 8x8 tile, where some passes are empty.
        for (width, height) in [(1, 1), (2, 1), (3, 2), (5, 5), (8, 8), (9, 9), (13, 7), (17, 3)] {
            let gray = { (x: Int, y: Int, _: Int) in (x * 7 + y * 13) % 256 }
            let header = TestPNGEncoder.header(width: width, height: height, bitDepth: 8, colorType: 0, interlaced: true)
            let raw = interlacedData(width: width, height: height, depth: 8, samplesPerPixel: 1, gray)
            let image = try PNGDecoder.decode(TestPNGEncoder.file(header: header, raw: raw))
            let expected = (0..<(width * height)).map { UInt8(gray($0 % width, $0 / width, 0)) }
            XCTAssertEqual(image.pixels, expected, "\(width)x\(height)")
        }
    }

    func testAdam7AtLowAndHighDepths() throws {
        let (width, height) = (11, 6)
        let bit = { (x: Int, y: Int, _: Int) in (x + y) % 2 }
        let oneBit = try PNGDecoder.decode(TestPNGEncoder.file(
            header: TestPNGEncoder.header(width: width, height: height, bitDepth: 1, colorType: 0, interlaced: true),
            raw: interlacedData(width: width, height: height, depth: 1, samplesPerPixel: 1, bit)))
        XCTAssertEqual(oneBit.pixels, (0..<(width * height)).map { UInt8(bit($0 % width, $0 / width, 0) * 255) })

        let color = { (x: Int, y: Int, c: Int) in (x * 4099 + y * 257 + c * 101) % 65536 }
        let sixteen = try PNGDecoder.decode(TestPNGEncoder.file(
            header: TestPNGEncoder.header(width: width, height: height, bitDepth: 16, colorType: 2, interlaced: true),
            raw: interlacedData(width: width, height: height, depth: 16, samplesPerPixel: 3, color)))
        XCTAssertEqual(sixteen.pixels, (0..<(width * height)).flatMap { index in
            (0..<3).map { UInt8(color(index % width, index / width, $0) >> 8) }
        })
    }

    func testOversizedImageDataIsRefusedBeforeInflating() {
        // Under the pixel limit, but 16-bit RGBA: about 1 GiB of image data.
        let header = TestPNGEncoder.header(width: 65535, height: 2048, bitDepth: 16, colorType: 6)
        XCTAssertThrowsError(try PNGDecoder.decode(TestPNGEncoder.file(header: header, raw: [0]))) { error in
            XCTAssertEqual(error as? PNGDecodingError, .unsupported("more than \(DecodingLimits.maximumPNGImageDataBytes) bytes of image data"))
        }
    }

    func testDataTooShortToFillTheImageIsRefusedBeforeInflating() throws {
        // 8000x8000 gray needs 64 MB of image data; no 100-odd bytes of
        // deflate data can expand that far, so nothing that size is allocated.
        let header = TestPNGEncoder.header(width: 8000, height: 8000, colorType: 0)
        let tiny = TestPNGEncoder.file(header: header, raw: [0, 1, 2, 3])
        XCTAssertThrowsError(try PNGDecoder.decode(tiny)) { error in
            XCTAssertEqual(error as? PNGDecodingError, .truncated)
        }

        // The limit is deflate's own (1032 output bytes per input byte), so
        // well-compressed data isn't caught by it: rows of zeros coded as
        // 258-byte matches, over a hundredfold smaller, still decode.
        let rows = 64, rowBytes = 1 + 258 * 15
        var writer = DeflateBitWriter()
        writer.write(1, bits: 1)
        writer.write(1, bits: 2)
        for _ in 0..<rows {
            writer.fixedLiteral(0) // filter type None
            writer.fixedLiteral(0)
            for _ in 0..<15 {
                writer.fixedLiteral(285) // length 258
                writer.writeCode(0, length: 5) // distance 1
            }
        }
        writer.fixedLiteral(256)
        let raw = [UInt8](repeating: 0, count: rows * (rowBytes + 1))
        let stream = [0x78, 0x01] + writer.bytes + TestPNGEncoder.bigEndian32(Int(PNGChecksum.adler32(raw)))
        XCTAssertGreaterThan(raw.count / stream.count, 100)
        var png = PNGDecoder.signature + TestPNGEncoder.header(width: rowBytes, height: rows, colorType: 0)
        png += TestPNGEncoder.chunk("IDAT", stream) + TestPNGEncoder.chunk("IEND", [])
        XCTAssertEqual(try PNGDecoder.decode(png).pixels, [UInt8](repeating: 0, count: rows * rowBytes))
    }

    func testTruncationAnywhereIsAnError() {
        let png = TestPNGEncoder.file(header: TestPNGEncoder.header(width: 2, height: 1), raw: rgbRows)
        for length in 0..<png.count {
            XCTAssertThrowsError(try PNGDecoder.readChunks(Array(png.prefix(length))), "\(length) bytes")
        }
        XCTAssertNoThrow(try PNGDecoder.readChunks(png))
    }
}
