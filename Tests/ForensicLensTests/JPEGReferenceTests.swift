import Foundation
import XCTest
import ImageDecoding

/// Decodes the fixtures in `Tests/DecoderFixtures/jpeg` and compares each
/// with the pixels libjpeg-turbo decodes it to.
///
/// The fixtures come from `scripts/decoder-fixtures/make_jpeg_fixtures.py`:
/// every chroma subsampling mode (4:4:4, 4:2:2, 4:2:0, 4:4:0, 4:1:1 and
/// mixed factors), baseline and progressive, restart intervals, optimized
/// Huffman tables, grayscale, one scan per component, Adobe and RGB
/// component IDs, and images smaller than one block. The references are
/// libjpeg-turbo 3.2's output with its default settings (islow inverse DCT,
/// fancy upsampling), saved as PPM or PGM.
///
/// Tolerance: at most 1 per channel. The decoder follows libjpeg-turbo's
/// integer inverse DCT, chroma upsampling and fixed-point color conversion,
/// and every fixture matched exactly when this was written; the one level
/// of slack only keeps a harmless rounding change from reading as a
/// regression. Anything larger is a real decoding bug.
final class JPEGReferenceTests: XCTestCase {
    static let directory = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent("DecoderFixtures")
        .appendingPathComponent("jpeg")
    static let tolerance = 1

    private func bytes(_ file: String) throws -> [UInt8] {
        [UInt8](try Data(contentsOf: Self.directory.appendingPathComponent(file)))
    }

    private func fixtureNames() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: Self.directory.path)
            .filter { $0.hasSuffix(".jpg") }
            .map { String($0.dropLast(4)) }
            .sorted()
    }

    private func reference(_ name: String) throws -> PixelBuffer {
        for suffix in [".ppm", ".pgm"] where FileManager.default.fileExists(atPath: Self.directory.appendingPathComponent(name + suffix).path) {
            return try ImageDecoder.decode(bytes(name + suffix))
        }
        throw XCTSkip("no reference for \(name)")
    }

    private func largestDifference(_ a: [UInt8], _ b: [UInt8]) -> Int {
        zip(a, b).reduce(0) { max($0, abs(Int($1.0) - Int($1.1))) }
    }

    func testEveryFixtureMatchesLibjpegTurbo() throws {
        let names = try fixtureNames()
        XCTAssertGreaterThanOrEqual(names.count, 27, "fixtures missing from \(Self.directory.path)")
        for name in names {
            let expected = try reference(name)
            let decoded: PixelBuffer
            do {
                decoded = try JPEGDecoder.decode(bytes(name + ".jpg"))
            } catch {
                XCTFail("\(name): \(error)")
                continue
            }
            XCTAssertEqual(decoded.width, expected.width, name)
            XCTAssertEqual(decoded.height, expected.height, name)
            XCTAssertEqual(decoded.channels, expected.channels, name)
            XCTAssertEqual(decoded.pixels.count, expected.pixels.count, name)
            XCTAssertLessThanOrEqual(largestDifference(decoded.pixels, expected.pixels), Self.tolerance, name)
        }
    }

    func testFixturesCoverEveryVariant() throws {
        let names = Set(try fixtureNames())
        for name in ["color-444-q90", "color-422-q90", "color-420-q90", "sampling-440", "sampling-411", "sampling-mixed",
                     "color-444-progressive", "color-422-progressive", "color-420-progressive", "gray-progressive",
                     "color-420-restart-3-blocks", "color-420-progressive-restart", "gray-q85",
                     "multiscan-420", "multiscan-422-restart-2", "adobe-rgb", "rgb-component-ids", "tiny-1x1-420"] {
            XCTAssertTrue(names.contains(name), name)
        }
    }

    func testGrayscaleLuminanceIsTheImage() throws {
        let jpeg = try bytes("gray-progressive.jpg")
        XCTAssertEqual(try JPEGDecoder.decode(jpeg, output: .luminance).pixels, try JPEGDecoder.decode(jpeg).pixels)
    }

    /// An eighth-scale decode of a progressive file skips its AC scans
    /// entirely; the result must still be the block means.
    func testEighthScaleOfProgressiveFileIsTheBlockMeans() throws {
        let jpeg = try bytes("gray-progressive.jpg")
        let full = try JPEGDecoder.decode(jpeg)
        let eighth = try JPEGDecoder.decode(jpeg, scale: .eighth, output: .luminance)
        XCTAssertEqual(eighth.width, (full.width + 7) / 8)
        XCTAssertEqual(eighth.height, (full.height + 7) / 8)
        for by in 0..<(full.height / 8) {
            for bx in 0..<(full.width / 8) {
                var sum = 0
                for y in 0..<8 {
                    for x in 0..<8 { sum += Int(full.pixels[(by * 8 + y) * full.width + bx * 8 + x]) }
                }
                XCTAssertEqual(Double(eighth.pixels[by * eighth.width + bx]), Double(sum) / 64, accuracy: 1.5, "block (\(bx), \(by))")
            }
        }
    }

    func testCMYKIsReportedAsUnsupported() throws {
        let jpeg = try bytes("unsupported/cmyk.jpg")
        XCTAssertThrowsError(try JPEGDecoder.decode(jpeg)) { error in
            XCTAssertEqual(error as? JPEGDecodingError, .unsupported("CMYK or YCCK color (four components)"))
        }
    }
}
