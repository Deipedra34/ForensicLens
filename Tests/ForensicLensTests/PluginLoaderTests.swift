import XCTest
import ForensicLensPluginAPI
@testable import ForensicLensPlugins

/// Loading real plugin libraries: in this process and through the helper,
/// and every way a plugin can fail to load -- each skipped with a reason
/// while the others load.
final class PluginLoaderTests: XCTestCase {
    private var directories: [URL] = []

    override func tearDown() {
        for directory in directories { try? FileManager.default.removeItem(at: directory) }
    }

    private func load(_ plugins: [(name: String, manifest: Data, library: URL)], isolation: PluginsConfig.Isolation,
                      disabled: [String] = [], host: URL? = PluginTestSupport.hostExecutable) throws -> PluginSet {
        let directory = try PluginTestSupport.pluginsDirectory(plugins)
        directories.append(directory)
        let config = PluginsConfig(directory: directory.path, disabled: disabled, timeout: 20, isolation: isolation)
        return PluginLoader.load(config: config, environment: [:], hostExecutable: host)
    }

    func testTheTestPluginLoadsInProcessAndThroughTheHelper() throws {
        let library = try PluginTestSupport.library("ForensicLensTestPlugin")
        for isolation in [PluginsConfig.Isolation.inProcess, .process] {
            let set = try load([("test", try PluginTestSupport.testManifest(), library)], isolation: isolation)
            XCTAssertEqual(set.problems, [], "\(isolation)")
            XCTAssertEqual(set.plugins.map(\.name), ["Test Plugin"])
            XCTAssertEqual(set.detectors.map(\.identifier), ["test.ok", "test.slow", "test.crash", "test.throws", "test.notapplicable"])
            XCTAssertEqual(set.detectors(for: .audio).map(\.identifier), ["test.ok"])
            XCTAssertEqual(set.logLines.first, "Plugin loaded: Test Plugin 0.1.0 by ForensicLens tests -- test.ok, test.slow, test.crash, test.throws, test.notapplicable")
            XCTAssertEqual(set.catalog().wording(for: "test.ok").name, "the test.ok check")
        }
    }

    func testAManifestThatDisagreesWithItsLibraryIsSkipped() throws {
        let library = try PluginTestSupport.library("ForensicLensTestPlugin")
        let extra = try PluginTestSupport.testManifest { object in
            var detectors = object["detectors"] as? [[String: Any]] ?? []
            detectors.append(["id": "test.missing", "name": "n", "inputs": ["image"], "looksFor": "l", "flagMeaning": "f", "caveat": "c"])
            object["detectors"] = detectors
        }
        let set = try load([("test", extra, library)], isolation: .inProcess)
        XCTAssertTrue(set.detectors.isEmpty)
        XCTAssertEqual(set.problems.map(\.reason), ["its library and manifest disagree about its detectors: the library doesn't provide test.missing"])

        let wrongInputs = try PluginTestSupport.testManifest { object in
            var detectors = object["detectors"] as? [[String: Any]] ?? []
            detectors[1]["inputs"] = ["audio"]
            object["detectors"] = detectors
        }
        XCTAssertEqual(try load([("test", wrongInputs, library)], isolation: .process).problems.map(\.reason),
                       ["its library and manifest disagree about its detectors: test.slow examines different inputs in the library than the manifest says"])
    }

    func testAFileThatIsntALibraryIsSkippedWithoutCrashing() throws {
        let fake = FileManager.default.temporaryDirectory.appendingPathComponent("not-a-library-\(UUID().uuidString)")
        try Data("this is not machine code".utf8).write(to: fake)
        defer { try? FileManager.default.removeItem(at: fake) }
        for isolation in [PluginsConfig.Isolation.inProcess, .process] {
            let set = try load([("fake", try PluginTestSupport.testManifest(), fake)], isolation: isolation)
            XCTAssertTrue(set.detectors.isEmpty)
            let reason = try XCTUnwrap(set.problems.first?.reason)
            XCTAssertTrue(reason.hasPrefix("its library couldn't be loaded"), "\(isolation): \(reason)")
        }
    }

    func testDuplicatesAreSkippedAndDisabledDetectorsListed() throws {
        let library = try PluginTestSupport.library("ForensicLensTestPlugin")
        let manifest = try PluginTestSupport.testManifest()
        let set = try load([("a", manifest, library), ("b", manifest, library)], isolation: .inProcess, disabled: ["test.slow"])
        XCTAssertEqual(set.plugins.count, 1)
        XCTAssertEqual(set.problems.map(\.description), ["b: another plugin with the identifier org.forensiclens.testplugin was already loaded"])
        XCTAssertFalse(try XCTUnwrap(set.detectors.first { $0.identifier == "test.slow" }).enabled)
        XCTAssertFalse(set.detectors(for: .image).contains { $0.identifier == "test.slow" })
        XCTAssertTrue(set.logLines.first?.contains("test.slow (disabled)") ?? false)

        let other = try PluginTestSupport.testManifest(identifier: "org.forensiclens.other")
        let clash = try load([("a", manifest, library), ("b", other, library)], isolation: .inProcess)
        XCTAssertEqual(clash.problems.map(\.reason), ["another plugin already provides detector test.ok"])
    }

    func testWithoutTheHelperProcessIsolationExplainsWhatToDo() throws {
        let library = try PluginTestSupport.library("ForensicLensTestPlugin")
        let set = try load([("test", try PluginTestSupport.testManifest(), library)], isolation: .process, host: nil)
        // The test runner isn't next to the helper, so it can't be found.
        if PluginHostLocator.find(environment: [:]) == nil {
            XCTAssertTrue(set.problems.first?.reason.contains("set FORENSICLENS_PLUGIN_HOST, or set plugins.isolation to in-process") ?? false, "\(set.problems)")
        }
        let missingHost = try load([("test", try PluginTestSupport.testManifest(), library)], isolation: .process, host: URL(fileURLWithPath: "/nonexistent/host"))
        XCTAssertTrue(missingHost.problems.first?.reason.hasPrefix("plugins can't be run in a separate process") ?? false, "\(missingHost.problems)")
    }

    func testNoDirectoryOrDisabledPluginsLoadNothing() {
        XCTAssertTrue(PluginLoader.load(config: PluginsConfig(enabled: false, directory: "/tmp"), environment: [:]).detectors.isEmpty)
        let none = PluginLoader.load(config: PluginsConfig(), environment: ["HOME": "/nonexistent"])
        XCTAssertTrue(none.plugins.isEmpty)
    }
}
