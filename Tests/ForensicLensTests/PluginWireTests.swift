import XCTest
@testable import ForensicLensPluginAPI

/// Requests and responses as bytes: round trips, and every malformed message
/// rejected with a reason rather than crashing.
final class PluginWireTests: XCTestCase {
    func testImageRequestsRoundTrip() throws {
        let pixels = PluginPixels(width: 3, height: 2, channels: 3, bytes: (0..<18).map { UInt8($0 * 7) })
        let input = PluginInput(kind: .image, pixels: pixels, metadata: ["format": "BMP"])
        let bytes = try PluginWire.encodeRequest(detector: "example.flatregions", input: input)
        XCTAssertEqual(Array(bytes[0..<4]), Array("FLP1".utf8))
        let decoded = try PluginWire.decodeRequest(bytes)
        XCTAssertEqual(decoded.detector, "example.flatregions")
        XCTAssertEqual(decoded.input, input)
    }

    func testAudioRequestsRoundTripBitForBit() throws {
        let samples: [Float] = [0, 0.5, -1, 1, .leastNonzeroMagnitude, -0.123456]
        let input = PluginInput(kind: .audio, audio: PluginAudio(sampleRate: 48_000, samples: samples), metadata: ["codec": "pcm_s16le"])
        let decoded = try PluginWire.decodeRequest(PluginWire.encodeRequest(detector: "example.clipping", input: input))
        XCTAssertEqual(decoded.input, input)
        XCTAssertEqual(decoded.input.audio?.samples.map(\.bitPattern), samples.map(\.bitPattern))
    }

    func testMalformedRequestsAreRejected() throws {
        let good = try PluginWire.encodeRequest(detector: "d", input: PluginInput(kind: .image, pixels: PluginPixels(width: 2, height: 2, channels: 1, bytes: [1, 2, 3, 4])))
        let cases: [([UInt8], String)] = [
            ([], "not a plugin request"),
            (Array("NOPE1234".utf8), "not a plugin request"),
            (Array(good.prefix(10)), "truncated request header"),
            (Array(good.dropLast()), "expected 4 pixel bytes, got 3"),
        ]
        for (bytes, reason) in cases {
            XCTAssertThrowsError(try PluginWire.decodeRequest(bytes)) { error in
                XCTAssertTrue("\(error)".contains(reason), "\(error) should mention \(reason)")
            }
        }
        // A header that claims absurd dimensions.
        let header = Array(#"{"detector":"d","kind":"image","width":0,"height":5,"channels":3,"metadata":{}}"#.utf8)
        let bogus = Array("FLP1".utf8) + PluginWire.littleEndian(UInt32(header.count)) + header
        XCTAssertThrowsError(try PluginWire.decodeRequest(bogus)) { error in
            XCTAssertEqual(error as? PluginWire.WireError, PluginWire.WireError("invalid image dimensions"))
        }
    }

    func testResponsesRoundTripAndGarbageIsRejected() throws {
        let finding = PluginFinding(analyzerID: "d", score: 40, summary: "s", indicators: [PluginIndicator(message: "m", weight: 40)])
        XCTAssertEqual(try PluginWire.decodeResponse(PluginWire.encodeResponse(.finding(finding))), .finding(finding))
        XCTAssertEqual(try PluginWire.decodeResponse(PluginWire.encodeResponse(.failure("out of memory"))), .failure("out of memory"))
        XCTAssertThrowsError(try PluginWire.decodeResponse(Array("not json".utf8)))
        XCTAssertThrowsError(try PluginWire.decodeResponse(Array("{}".utf8))) { error in
            XCTAssertTrue("\(error)".contains("neither a finding nor an error"))
        }
    }

    func testDetectorDescriptionsRoundTrip() throws {
        let descriptions = [PluginWire.DetectorDescription(identifier: "a.b", inputKinds: [.image, .audio])]
        let bytes = Array(try JSONEncoder().encode(descriptions))
        XCTAssertEqual(try PluginWire.decodeDescriptions(bytes), descriptions)
        XCTAssertThrowsError(try PluginWire.decodeDescriptions(Array("[{".utf8)))
    }

    func testLittleEndianIntegers() {
        XCTAssertEqual(PluginWire.littleEndian(0x0403_0201), [1, 2, 3, 4])
        XCTAssertEqual(PluginWire.readUInt32([9, 1, 2, 3, 4], at: 1), 0x0403_0201)
    }
}
