import Foundation
import XCTest
import ImageDecoding

/// Damaged and hostile JPEG files: each must fail with an error or decode
/// to a well-formed image -- never crash, hang, or read out of bounds --
/// and `ImageData.load` must always fall back to metadata-only analysis
/// rather than throw.
final class JPEGMalformedInputTests: XCTestCase {
    private func fixture(_ name: String) throws -> [UInt8] {
        [UInt8](try Data(contentsOf: JPEGReferenceTests.directory.appendingPathComponent(name + ".jpg")))
    }

    func testTruncationAtEveryOffset() throws {
        for name in ["tiny-2x3-420", "gray-restart-2-blocks", "color-420-optimized-huffman", "multiscan-420",
                     "gray-progressive", "odd-17x9-422-progressive"] {
            let jpeg = try fixture(name)
            let complete = try JPEGDecoder.decode(jpeg)
            let progressive = name.contains("progressive")
            for length in 0..<jpeg.count {
                let prefix = Array(jpeg.prefix(length))
                // A sequential file cut inside its end-of-image marker still
                // holds the whole image, as libjpeg agrees; anything shorter
                // is an error. A progressive file needs the marker to know
                // no scan is missing.
                if let decoded = try? JPEGDecoder.decode(prefix) {
                    XCTAssertFalse(progressive, "\(name) decoded at \(length) bytes")
                    XCTAssertGreaterThanOrEqual(length, jpeg.count - 2, "\(name) decoded at \(length) bytes")
                    XCTAssertEqual(decoded, complete, "\(name) at \(length) bytes")
                }
                if length >= 2 {
                    let image = try ImageData.load(prefix)
                    XCTAssertEqual(image.format, .jpeg)
                    XCTAssertTrue(image.pixels == nil || image.pixels == complete, "\(name) at \(length) bytes")
                    XCTAssertTrue((image.pixels == nil) != (image.pixelDecodingFailure == nil), "\(name) at \(length) bytes")
                }
            }
        }
    }

    /// An 8x8 grayscale baseline image: quantization table, frame, the
    /// given Huffman table segment as DC table 0 (and a one-code AC table
    /// 0), and one scan of `scanData`.
    private func grayImage(dcTable: [UInt8], scanData: [UInt8]) -> [UInt8] {
        var jpeg: [UInt8] = [0xFF, 0xD8]
        jpeg += [0xFF, 0xDB, 0x00, 0x43, 0x00] + [UInt8](repeating: 1, count: 64)
        jpeg += [0xFF, 0xC0, 0x00, 0x0B, 0x08, 0x00, 0x08, 0x00, 0x08, 0x01, 0x01, 0x11, 0x00]
        jpeg += [0xFF, 0xC4, UInt8((2 + dcTable.count) >> 8), UInt8((2 + dcTable.count) & 0xFF)] + dcTable
        // AC table: one code of length 1 for end-of-block.
        jpeg += [0xFF, 0xC4, 0x00, 0x14, 0x10, 1] + [UInt8](repeating: 0, count: 15) + [0x00]
        jpeg += [0xFF, 0xDA, 0x00, 0x08, 0x01, 0x01, 0x00, 0x00, 0x3F, 0x00]
        return jpeg + scanData + [0xFF, 0xD9]
    }

    /// A DC table segment body: class 0, id 0, the counts of codes of
    /// lengths 1...16, then the symbols.
    private func dcTable(counts: [UInt8], symbols: [UInt8]) -> [UInt8] {
        [0x00] + counts + [UInt8](repeating: 0, count: 16 - counts.count) + symbols
    }

    func testBadHuffmanTablesAreCorrupt() {
        // The well-formed version decodes: DC category 0 ("0"), then EOB ("0").
        XCTAssertNoThrow(try JPEGDecoder.decode(grayImage(dcTable: dcTable(counts: [1], symbols: [0]), scanData: [0x00])))

        let cases: [([UInt8], [UInt8], String)] = [
            // Three one-bit codes: there are only two.
            (dcTable(counts: [3], symbols: [0, 1, 2]), [0x00], "over-subscribed Huffman table"),
            // 257 codes, for at most 256 symbols.
            (dcTable(counts: [0, 0, 0, 0, 0, 0, 0, 255, 2], symbols: [UInt8](repeating: 0, count: 257)), [0x00], "bad Huffman table"),
            // More symbols counted than the segment holds.
            (dcTable(counts: [0, 5], symbols: [0]), [0x00], "bad Huffman table"),
            // The only code is "00"; the data starts "11".
            (dcTable(counts: [0, 1], symbols: [0]), [0xC0], "invalid Huffman code"),
            // A DC difference of category 12 doesn't exist for 8-bit samples.
            (dcTable(counts: [1], symbols: [12]), [0x00, 0x00], "bad DC coefficient"),
        ]
        for (table, data, message) in cases {
            XCTAssertThrowsError(try JPEGDecoder.decode(grayImage(dcTable: table, scanData: data)), message) { error in
                XCTAssertEqual(error as? JPEGDecodingError, .corrupt(message))
            }
        }
    }

    func testRandomDamageNeverCrashes() throws {
        // A fixed sequence, so a failure can be reproduced.
        var state: UInt64 = 0x9E37_79B9_7F4A_7C15
        func next(_ bound: Int) -> Int {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((state >> 33) % UInt64(bound))
        }
        var outcomes = 0
        for name in ["color-420-progressive", "multiscan-422-restart-2", "sampling-mixed", "adobe-rgb", "color-444-q90"] {
            let jpeg = try fixture(name)
            for _ in 0..<200 {
                var damaged = jpeg
                for _ in 0..<(1 + next(4)) {
                    damaged[2 + next(jpeg.count - 2)] = UInt8(next(256))
                }
                for scale in [JPEGDecoder.Scale.full, .eighth] {
                    if let image = try? JPEGDecoder.decode(damaged, scale: scale) {
                        XCTAssertEqual(image.pixels.count, image.width * image.height * image.channels)
                    }
                }
                _ = try? JPEGDecoder.frameInfo(damaged)
                outcomes += 1
            }
        }
        XCTAssertEqual(outcomes, 1000)
    }
}
