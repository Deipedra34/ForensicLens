import XCTest
import ForensicLensPluginAPI
@testable import ForensicLensPlugins

/// Per-plugin timeouts and crash isolation, against the test plugin's
/// deliberately slow and crashing detectors.
///
/// A crash can only be contained with process isolation: in-process, a
/// crashing plugin takes the whole process down, test runner included, so
/// that case is documented rather than tested.
final class PluginIsolationTests: XCTestCase {
    private var directory: URL?

    override func tearDown() {
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }

    private func runner(_ isolation: PluginsConfig.Isolation) throws -> any PluginRunner {
        let library = try PluginTestSupport.library("ForensicLensTestPlugin")
        let root = try PluginTestSupport.pluginsDirectory([("test", try PluginTestSupport.testManifest(), library)])
        directory = root
        let set = PluginLoader.load(config: PluginsConfig(directory: root.path, isolation: isolation), environment: [:],
                                    hostExecutable: PluginTestSupport.hostExecutable)
        XCTAssertEqual(set.problems, [])
        return try XCTUnwrap(set.detectors.first).runner
    }

    private func request(_ detector: String) throws -> [UInt8] {
        try PluginWire.encodeRequest(detector: detector, input: PluginInput(kind: .image, pixels: PluginPixels(width: 8, height: 8, channels: 1, bytes: [UInt8](repeating: 90, count: 64))))
    }

    // MARK: - Timeouts

    func testASlowPluginIsStoppedAtTheTimeoutThroughTheHelper() throws {
        let runner = try runner(.process)
        let started = Date()
        XCTAssertEqual(runner.call(try request("test.slow"), timeout: 2), .timedOut(2))
        XCTAssertLessThan(Date().timeIntervalSince(started), 10, "the helper is killed, not waited for (the detector sleeps 60 s)")
    }

    func testASlowPluginIsAbandonedAtTheTimeoutInProcess() throws {
        let runner = try runner(.inProcess)
        let started = Date()
        XCTAssertEqual(runner.call(try request("test.slow"), timeout: 1), .timedOut(1))
        XCTAssertLessThan(Date().timeIntervalSince(started), 5)
        // The abandoned call keeps sleeping on its own thread; other calls still work.
        guard case .response(.finding(let finding)) = runner.call(try request("test.ok"), timeout: 10) else {
            return XCTFail("the plugin's other detectors should still answer")
        }
        XCTAssertEqual(finding.score, 55)
    }

    // MARK: - Crashes

    func testACrashingPluginTakesDownOnlyItsHelper() throws {
        let runner = try runner(.process)
        guard case .crashed(let reason) = runner.call(try request("test.crash"), timeout: 20) else {
            return XCTFail("the crash should be reported as one")
        }
        XCTAssertTrue(reason.hasPrefix("the plugin crashed (signal") || reason.hasPrefix("the plugin's process exited"), reason)

        // This process is still here, and the plugin's next call runs normally.
        guard case .response(.finding(let finding)) = runner.call(try request("test.ok"), timeout: 20) else {
            return XCTFail("a crash in one call must not affect the next")
        }
        XCTAssertEqual(finding.analyzerID, "test.ok")
        XCTAssertEqual(finding.indicators.first?.regions, [PluginRegion(x: 0, y: 0, width: 4, height: 4)])
    }

    func testAThrowingDetectorIsAnErrorMessage() throws {
        for isolation in [PluginsConfig.Isolation.process, .inProcess] {
            XCTAssertEqual(try runner(isolation).call(try request("test.throws"), timeout: 20), .response(.failure("deliberate failure")), "\(isolation)")
        }
    }

    func testRetiredPluginsKeepTheFirstReason() {
        let health = PluginHealth()
        XCTAssertNil(health.reason(for: "p"))
        health.disable("p", reason: "timed out")
        health.disable("p", reason: "crashed")
        XCTAssertEqual(health.reason(for: "p"), "timed out")
    }
}
