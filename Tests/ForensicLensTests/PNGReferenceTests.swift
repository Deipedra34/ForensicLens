import Foundation
import XCTest
@testable import ImageDecoding

/// Decodes the fixtures in `Tests/DecoderFixtures/png` and compares each,
/// byte for byte, with the pixels it must decode to.
///
/// The fixtures come from `scripts/decoder-fixtures/make_png_fixtures.py`:
/// every color type at every bit depth it allows, Adam7 interlacing
/// (including images too small to fill every pass), all five row filters,
/// stored, fixed-Huffman and dynamic-Huffman deflate blocks, image data
/// split over many IDAT chunks, and ancillary chunks the decoder skips.
/// The references hold the 8-bit result: 16-bit samples keep their high
/// byte, alpha is dropped, palettes expand to RGB. They are what libpng
/// produces with png_set_strip_16 and png_set_strip_alpha;
/// `check_png_fixtures.py` checks that in CI.
///
/// PNG is lossless, so there is no tolerance: every byte must match.
final class PNGReferenceTests: XCTestCase {
    static let directory = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent("DecoderFixtures")
        .appendingPathComponent("png")

    private func bytes(_ file: String) throws -> [UInt8] {
        [UInt8](try Data(contentsOf: Self.directory.appendingPathComponent(file)))
    }

    private func fixtureNames() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: Self.directory.path)
            .filter { $0.hasSuffix(".png") }
            .map { String($0.dropLast(4)) }
            .sorted()
    }

    private func reference(_ name: String) throws -> PixelBuffer {
        for suffix in [".ppm", ".pgm"] where FileManager.default.fileExists(atPath: Self.directory.appendingPathComponent(name + suffix).path) {
            return try ImageDecoder.decode(bytes(name + suffix))
        }
        throw XCTSkip("no reference for \(name)")
    }

    func testEveryFixtureMatchesItsReferenceExactly() throws {
        let names = try fixtureNames()
        XCTAssertGreaterThanOrEqual(names.count, 41, "fixtures missing from \(Self.directory.path)")
        for name in names {
            let expected = try reference(name)
            let decoded: PixelBuffer
            do {
                decoded = try PNGDecoder.decode(bytes(name + ".png"))
            } catch {
                XCTFail("\(name): \(error)")
                continue
            }
            XCTAssertEqual(decoded.width, expected.width, name)
            XCTAssertEqual(decoded.height, expected.height, name)
            XCTAssertEqual(decoded.channels, expected.channels, name)
            if decoded.pixels != expected.pixels {
                let first = zip(decoded.pixels, expected.pixels).enumerated().first { $0.element.0 != $0.element.1 }?.offset
                XCTFail("\(name): pixels differ, first at byte \(first.map(String.init) ?? "count")")
            }
        }
    }

    func testFixturesCoverEveryColorTypeAndDepth() throws {
        let names = Set(try fixtureNames())
        let required = [
            "gray-1", "gray-2", "gray-4", "gray-8", "gray-16", "rgb-8", "rgb-16",
            "palette-1", "palette-2", "palette-4", "palette-8",
            "gray-alpha-8", "gray-alpha-16", "rgba-8", "rgba-16",
            "gray-1-interlaced", "gray-2-interlaced", "gray-4-interlaced", "gray-8-interlaced", "gray-16-interlaced",
            "rgb-8-interlaced", "rgb-16-interlaced", "palette-4-interlaced", "palette-8-interlaced",
            "gray-alpha-8-interlaced", "rgba-16-interlaced", "tiny-1x1-interlaced", "tiny-3x2-interlaced",
            "stored-blocks", "fixed-huffman", "huffman-only", "run-length", "many-idat-chunks", "one-byte-idat-chunks",
        ]
        for name in required {
            XCTAssertTrue(names.contains(name), name)
        }
    }

    func testFixturesUseEveryFilterType() throws {
        // The generator rotates through the filter types row by row; check
        // that the committed files really contain all five.
        var seen = Set<UInt8>()
        for name in ["gray-8", "rgb-16", "stored-blocks"] {
            let file = try bytes(name + ".png")
            let header = try PNGDecoder.header(file)
            var chunks = try PNGChunkReader(file)
            var compressed: [UInt8] = []
            while let chunk = try chunks.next() {
                if chunk.type == PNGChunkReader.IDAT { compressed += chunk.data }
            }
            let rowStride = 1 + header.rowBytes(header.width)
            let raw = try ZlibStream.decompress(compressed, expectedSize: rowStride * header.height)
            seen.formUnion(stride(from: 0, to: raw.count, by: rowStride).map { raw[$0] })
        }
        XCTAssertEqual(seen, [0, 1, 2, 3, 4])
    }
}
