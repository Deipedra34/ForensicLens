import XCTest
import CForensicLensPlugin
@testable import ForensicLensPluginAPI

/// The C table a plugin exports, driven the way the host drives it: through
/// its function pointers, with bytes in and bytes out.
final class PluginExportTests: XCTestCase {
    struct Brightness: ForensicDetector {
        let identifier = "test.brightness"
        let inputKinds: Set<PluginInputKind> = [.image, .video]

        func analyze(_ input: PluginInput) throws -> PluginFinding {
            guard let pixels = input.pixels else { return .notApplicable(identifier, reason: "No pixels") }
            let mean = pixels.bytes.reduce(0) { $0 + Double($1) } / Double(max(1, pixels.bytes.count))
            return PluginFinding(analyzerID: identifier, score: mean > 200 ? 70 : 0, summary: "Mean brightness \(Int(mean)).")
        }
    }

    struct Failing: ForensicDetector {
        struct Broken: Error, CustomStringConvertible { var description: String { "the model file is missing" } }
        let identifier = "test.failing"
        let inputKinds: Set<PluginInputKind> = [.audio]
        func analyze(_ input: PluginInput) throws -> PluginFinding { throw Broken() }
    }

    private func table() -> FLPluginV1 {
        PluginExport.register([Brightness(), Failing()]).assumingMemoryBound(to: FLPluginV1.self).pointee
    }

    /// Calls a table function and copies the buffer it returns, releasing it.
    private func call(_ table: FLPluginV1, _ request: [UInt8]) throws -> PluginWire.Response {
        let analyze = try XCTUnwrap(table.analyze)
        let release = try XCTUnwrap(table.release)
        let buffer = request.withUnsafeBufferPointer { analyze($0.baseAddress, Int64($0.count)) }
        defer { release(buffer) }
        let bytes = Array(UnsafeBufferPointer(start: buffer.data, count: Int(buffer.length)))
        return try PluginWire.decodeResponse(bytes)
    }

    func testTheTableDescribesTheDetectors() throws {
        let table = table()
        XCTAssertEqual(Int(table.api_version), PluginAPIVersion.current)
        let describe = try XCTUnwrap(table.describe)
        let release = try XCTUnwrap(table.release)
        let buffer = describe()
        defer { release(buffer) }
        let descriptions = try PluginWire.decodeDescriptions(Array(UnsafeBufferPointer(start: buffer.data, count: Int(buffer.length))))
        XCTAssertEqual(descriptions, [PluginWire.DetectorDescription(identifier: "test.brightness", inputKinds: [.image, .video]),
                                      PluginWire.DetectorDescription(identifier: "test.failing", inputKinds: [.audio])])
    }

    func testRequestsRunTheNamedDetector() throws {
        let bright = PluginInput(kind: .image, pixels: PluginPixels(width: 2, height: 2, channels: 1, bytes: [250, 250, 250, 250]))
        let response = try call(table(), PluginWire.encodeRequest(detector: "test.brightness", input: bright))
        XCTAssertEqual(response, .finding(PluginFinding(analyzerID: "test.brightness", score: 70, summary: "Mean brightness 250.")))
    }

    func testErrorsComeBackAsMessagesNotCrashes() throws {
        let audio = PluginInput(kind: .audio, audio: PluginAudio(sampleRate: 8000, samples: [0, 0]))
        XCTAssertEqual(try call(table(), PluginWire.encodeRequest(detector: "test.failing", input: audio)), .failure("the model file is missing"))
        XCTAssertEqual(try call(table(), PluginWire.encodeRequest(detector: "test.unknown", input: audio)), .failure("this plugin has no detector \"test.unknown\""))
        XCTAssertEqual(try call(table(), PluginWire.encodeRequest(detector: "test.brightness", input: audio)), .failure("test.brightness doesn't examine audio input"))
        if case .failure(let message) = try call(table(), [1, 2, 3]) {
            XCTAssertTrue(message.contains("not a plugin request"), message)
        } else {
            XCTFail("garbage must fail")
        }
        XCTAssertEqual(try call(table(), []), .failure("empty request"))
    }

    func testRegisteringAgainKeepsOneTable() {
        let first = PluginExport.register([Brightness()])
        let second = PluginExport.register([Brightness(), Failing()])
        XCTAssertEqual(first, second)
        XCTAssertEqual(PluginExport.detectors().map(\.identifier), ["test.brightness", "test.failing"])
    }
}
