import XCTest
import ForensicLens
@testable import ForensicLensPlugins

/// Finding plugins on disk and reading the `plugins:` config section --
/// without loading any library, so every problem here is caught before a
/// plugin's code could run.
final class PluginDiscoveryTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("plugins-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    /// A plugin directory with `manifest` and, unless `library` is false, an
    /// (empty) library file of the right name.
    @discardableResult
    private func plugin(_ name: String, manifest: String = PluginManifestTests.validJSON, library: Bool = true) throws -> URL {
        let directory = root.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data(manifest.utf8).write(to: directory.appendingPathComponent(PluginManifest.fileName))
        if library {
            try Data().write(to: directory.appendingPathComponent(PluginLibraryFile.fileName(for: "ExampleFlatRegionsPlugin")))
        }
        return directory
    }

    func testValidPluginsAreFoundAndInvalidOnesExplained() throws {
        try plugin("a-good")
        try plugin("b-no-library", library: false)
        try plugin("c-incompatible", manifest: PluginManifestTests.validJSON.replacingOccurrences(of: "\"apiVersion\": 1", with: "\"apiVersion\": 9"))
        try plugin("d-broken", manifest: "{ not json")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("e-empty"), withIntermediateDirectories: true)
        try Data("stray file".utf8).write(to: root.appendingPathComponent("README.txt"))

        let (plugins, problems) = PluginDiscovery.discover(in: root)
        XCTAssertEqual(plugins.map(\.directory.lastPathComponent), ["a-good"])
        XCTAssertEqual(plugins.first?.library.lastPathComponent, PluginLibraryFile.fileName(for: "ExampleFlatRegionsPlugin"))
        XCTAssertEqual(problems.map(\.location), ["b-no-library", "c-incompatible", "d-broken", "e-empty"], "a stray file isn't a plugin, and isn't a problem")
        XCTAssertTrue(problems[0].reason.contains("isn't next to the manifest"), problems[0].reason)
        XCTAssertTrue(problems[1].reason.contains("targets plugin API version 9"), problems[1].reason)
        XCTAssertTrue(problems[2].reason.contains("isn't valid JSON"), problems[2].reason)
        XCTAssertEqual(problems[3].reason, "no forensiclens-plugin.json in it")
        XCTAssertEqual(problems[3].description, "e-empty: no forensiclens-plugin.json in it")
    }

    func testAMissingPluginsDirectoryIsOneProblem() {
        let (plugins, problems) = PluginDiscovery.discover(in: root.appendingPathComponent("nope"))
        XCTAssertTrue(plugins.isEmpty)
        XCTAssertEqual(problems.map(\.reason), ["the plugins directory doesn't exist"])
    }

    #if !os(Windows)
    func testALibraryLinkingOutOfItsDirectoryIsRefused() throws {
        let directory = try plugin("linked", library: false)
        let outside = root.appendingPathComponent("elsewhere.bin")
        try Data().write(to: outside)
        try FileManager.default.createSymbolicLink(at: directory.appendingPathComponent(PluginLibraryFile.fileName(for: "ExampleFlatRegionsPlugin")),
                                                   withDestinationURL: outside)
        let problem = try XCTUnwrap(PluginDiscovery.discover(in: root).problems.first)
        XCTAssertTrue(problem.reason.contains("is a link to a file outside the plugin's directory"), problem.reason)
    }
    #endif

    func testLibraryFileNamesFollowThePlatform() {
        #if os(macOS)
        XCTAssertEqual(PluginLibraryFile.fileName(for: "Example"), "libExample.dylib")
        #elseif os(Linux)
        XCTAssertEqual(PluginLibraryFile.fileName(for: "Example"), "libExample.so")
        #endif
    }

    // MARK: - Config

    func testThePluginsSectionParses() throws {
        let config = try ConfigLoader.parse("""
        plugins:
          enabled: yes
          directory: ~/my-plugins
          disabled: [example.flatregions, "example.clipping"]
          timeout: 5
          isolation: in-process
        """)
        XCTAssertEqual(try PluginsConfig.from(config), PluginsConfig(enabled: true, directory: "~/my-plugins",
                                                                     disabled: ["example.flatregions", "example.clipping"], timeout: 5, isolation: .inProcess))
        XCTAssertEqual(try PluginsConfig.from(.default), .default)
        XCTAssertEqual(PluginsConfig.default.isolation, .process)
        XCTAssertEqual(PluginsConfig.default.timeout, 30)
    }

    func testBadPluginsSettingsAreRejected() {
        let cases: [([String: String], String)] = [
            (["timeout": "0"], "plugins.timeout must be a number of seconds from 1 to 3600"),
            (["timeout": "soon"], "plugins.timeout must be a number of seconds from 1 to 3600"),
            (["isolation": "sandbox"], "plugins.isolation must be process or in-process"),
            (["enabled": "maybe"], "plugins.enabled must be true or false"),
            (["autoupdate": "true"], "unknown key \"autoupdate\" under \"plugins\""),
        ]
        for (settings, expected) in cases {
            XCTAssertThrowsError(try PluginsConfig.parse(settings)) { error in
                XCTAssertTrue("\(error)".contains(expected), "\(error)")
            }
        }
    }

    func testThePluginsDirectoryIsResolvedInOrder() {
        XCTAssertEqual(PluginsConfig(directory: root.path).resolvedDirectory(environment: [:])?.path, root.path)
        XCTAssertEqual(PluginsConfig().resolvedDirectory(environment: [PluginsConfig.environmentKey: root.path])?.path, root.path)
        XCTAssertEqual(PluginsConfig(directory: "~/x").resolvedDirectory(environment: [:])?.path,
                       FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("x").path)
    }

    func testTheShippedConfigDocumentsThePluginDefaults() throws {
        let path = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("forensiclens.yaml").path
        XCTAssertEqual(try PluginsConfig.from(ConfigLoader.load(contentsOfFile: path)), .default)
    }
}
