import Foundation
import XCTest
@testable import ImageDecoding

/// Damaged PNG files, made from the reference fixtures: every one must
/// fail with an error -- never crash, hang, or quietly decode to a
/// different image.
final class PNGMalformedInputTests: XCTestCase {
    private func fixture(_ name: String) throws -> [UInt8] {
        [UInt8](try Data(contentsOf: PNGReferenceTests.directory.appendingPathComponent(name + ".png")))
    }

    /// Fixtures with a single IDAT chunk and no ancillary chunks, so every
    /// byte of the file matters.
    private let compactFixtures = ["gray-4-interlaced", "palette-2", "rgba-16", "tiny-3x2-interlaced"]

    func testTruncationAtEveryOffsetIsAnError() throws {
        for name in compactFixtures + ["many-idat-chunks"] {
            let png = try fixture(name)
            for length in 0..<png.count {
                XCTAssertThrowsError(try PNGDecoder.decode(Array(png.prefix(length))), "\(name) cut to \(length) bytes")
            }
            XCTAssertThrowsError(try ImageData.load(Array(png.prefix(png.count / 2)))) { error in
                XCTAssertTrue(error is ImageDecodingError, "\(name): \(error)")
            }
        }
    }

    func testDataAfterTheEndChunkIsIgnored() throws {
        // As libpng does: nothing after IEND is read.
        let png = try fixture("rgb-8")
        XCTAssertEqual(try PNGDecoder.decode(png + Array("trailing bytes".utf8)), try PNGDecoder.decode(png))
    }

    func testEveryCorruptedByteIsCaught() throws {
        // Each chunk's CRC covers its type and data; the signature, the
        // lengths and the CRCs themselves are checked by parsing. So one
        // changed byte anywhere is an error -- including a flipped case bit
        // that turns a critical chunk into an ancillary one, which is then
        // skipped for its bad CRC and leaves the image incomplete.
        for name in compactFixtures {
            let png = try fixture(name)
            for index in png.indices {
                for mask: UInt8 in [0x01, 0x20, 0x80, 0xFF] {
                    var damaged = png
                    damaged[index] ^= mask
                    XCTAssertThrowsError(try PNGDecoder.decode(damaged), "\(name): byte \(index) ^ \(mask)")
                }
            }
        }
    }

    func testCorruptImageDataBehindAValidCRCIsCaughtOrHarmless() throws {
        // Damage the compressed stream and fix up the CRC, so only the
        // inflater, the Adler-32 check and the filters stand in the way.
        // The result is an error, or -- where the change only touched bits
        // deflate ignores, such as the padding after the last block --
        // exactly the original image.
        for name in compactFixtures {
            let png = try fixture(name)
            let original = try PNGDecoder.decode(png)
            let idat = try XCTUnwrap(idatRange(png), name)
            for index in idat {
                for mask: UInt8 in [0x01, 0x10, 0x80] {
                    var damaged = png
                    damaged[index] ^= mask
                    let crc = PNGChecksum.crc32(damaged[(idat.lowerBound - 4)..<idat.upperBound])
                    damaged.replaceSubrange(idat.upperBound..<(idat.upperBound + 4), with: TestPNGEncoder.bigEndian32(Int(crc)))
                    if let decoded = try? PNGDecoder.decode(damaged) {
                        XCTAssertEqual(decoded, original, "\(name): byte \(index) ^ \(mask) decoded to a different image")
                    }
                }
            }
        }
    }

    /// The data bytes of the file's only IDAT chunk.
    private func idatRange(_ png: [UInt8]) -> Range<Int>? {
        var position = 8
        while position + 8 <= png.count {
            let length = png[position..<(position + 4)].reduce(0) { $0 << 8 | Int($1) }
            if Array(png[(position + 4)..<(position + 8)]) == Array("IDAT".utf8) {
                return (position + 8)..<(position + 8 + length)
            }
            position += 12 + length
        }
        return nil
    }

    func testRandomDamageNeverCrashes() throws {
        // Several random bytes changed at once, in the compressed stream
        // with the CRC fixed up, and fed both to the whole decoder and
        // straight to the inflater, which has no Adler-32 check to stop
        // it early. A fixed sequence, so a failure can be reproduced.
        var state: UInt64 = 0x2545_F491_4F6C_DD1D
        func next(_ bound: Int) -> Int {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((state >> 33) % UInt64(bound))
        }
        var outcomes = 0
        for name in compactFixtures + ["fixed-huffman", "huffman-only", "run-length", "stored-blocks", "rgb-16-interlaced"] {
            let png = try fixture(name)
            let expectedSize = try PNGDecoder.decode(png).pixels.count * 2
            let idat = try XCTUnwrap(idatRange(png), name)
            for _ in 0..<150 {
                var damaged = png
                for _ in 0..<(1 + next(4)) {
                    damaged[idat.lowerBound + next(idat.count)] = UInt8(next(256))
                }
                let crc = PNGChecksum.crc32(damaged[(idat.lowerBound - 4)..<idat.upperBound])
                damaged.replaceSubrange(idat.upperBound..<(idat.upperBound + 4), with: TestPNGEncoder.bigEndian32(Int(crc)))
                if let image = try? PNGDecoder.decode(damaged) {
                    XCTAssertEqual(image.pixels.count, image.width * image.height * image.channels, name)
                }
                if let result = try? Inflater.inflate(damaged, from: idat.lowerBound + 2, expectedSize: expectedSize) {
                    XCTAssertEqual(result.output.count, expectedSize, name)
                }
                outcomes += 1
            }
        }
        XCTAssertEqual(outcomes, 150 * 9)
    }

    func testDecompressionBombIsStoppedAtTheImageSize() throws {
        // A 1x1 image whose data would inflate to about 10 MB.
        var writer = DeflateBitWriter()
        writer.write(1, bits: 1)
        writer.write(1, bits: 2)
        writer.fixedLiteral(0)
        for _ in 0..<40_000 {
            writer.fixedLiteral(285) // length 258
            writer.writeCode(0, length: 5) // distance 1
        }
        writer.fixedLiteral(256)
        let stream = [0x78, 0x01] + writer.bytes + TestPNGEncoder.bigEndian32(1)
        var png = PNGDecoder.signature + TestPNGEncoder.header(width: 1, height: 1, colorType: 0)
        png += TestPNGEncoder.chunk("IDAT", stream) + TestPNGEncoder.chunk("IEND", [])
        XCTAssertThrowsError(try PNGDecoder.decode(png)) { error in
            XCTAssertEqual(error as? PNGDecodingError, .corrupt(Inflater.tooMuchData))
        }
    }

    func testOversizedDimensionsAreRefusedFromTheHeader() throws {
        var png = try fixture("rgb-8")
        // Width 0x7FFFFFFF, with the IHDR CRC fixed up: a valid-looking header.
        png.replaceSubrange(16..<20, with: [0x7F, 0xFF, 0xFF, 0xFF])
        png.replaceSubrange(29..<33, with: TestPNGEncoder.bigEndian32(Int(PNGChecksum.crc32(png[12..<29]))))
        XCTAssertThrowsError(try PNGDecoder.decode(png)) { error in
            XCTAssertEqual(error as? PNGDecodingError, .unsupported("more than \(DecodingLimits.maximumPixelCount) pixels"))
        }
        XCTAssertThrowsError(try ImageData.load(png)) { error in
            XCTAssertEqual(error as? ImageDecodingError, .unsupportedFormat("PNG with more than \(DecodingLimits.maximumPixelCount) pixels"))
        }
    }
}
