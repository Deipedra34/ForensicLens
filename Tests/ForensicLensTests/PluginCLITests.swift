import XCTest
import ImageDecoding
import ForensicLensPluginAPI
@testable import ForensicLens
@testable import ForensicLensPlugins
@testable import forensiclens_cli

/// The CLI with plugins: loading them from the config or `--plugins`,
/// running a plugin detector by name, `--disable`, `--no-plugins`, and the
/// `detectors` listing.
final class PluginCLITests: XCTestCase {
    private var directories: [URL] = []

    override func tearDown() {
        for directory in directories { try? FileManager.default.removeItem(at: directory) }
    }

    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("forensiclens-plugin-cli-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        directories.append(url)
        return url
    }

    /// A working directory with the image with a flat square, the example
    /// plugin installed, and a config that loads it in this process (the
    /// test runner isn't next to the helper executable).
    private func setUpExample() throws -> (root: URL, image: String, config: String, plugins: String) {
        let library = try PluginTestSupport.library("ExampleFlatRegionsPlugin")
        let manifest = try Data(contentsOf: PluginIntegrationTests.exampleDirectory.appendingPathComponent(PluginManifest.fileName))
        let plugins = try PluginTestSupport.pluginsDirectory([("flatregions", manifest, library)])
        directories.append(plugins)

        let root = try temporaryDirectory()
        let image = root.appendingPathComponent("flat.bmp")
        let pixels = try XCTUnwrap(try PluginIntegrationTests.imageWithFlatSquare().pixels)
        try Data(ImageEncoder.encodeBMP(pixels)).write(to: image)
        let config = root.appendingPathComponent("forensiclens.yaml")
        try """
        plugins:
          enabled: true
          directory: \(plugins.path)
          isolation: in-process
        """.write(to: config, atomically: true, encoding: .utf8)
        return (root, image.path, config.path, plugins.path)
    }

    /// Runs the CLI with `--json --output`, returning the exit status and the analyzer IDs of the report's findings.
    private func run(_ arguments: [String], in root: URL) async throws -> (status: Int32, findings: [String: Double]) {
        let output = root.appendingPathComponent("report-\(UUID().uuidString).json")
        let status = await CLI.run(arguments: ["forensiclens-cli"] + arguments + ["--json", "--output", output.path])
        guard status == 0 else { return (status, [:]) }
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: output)) as? [String: Any])
        let findings = try XCTUnwrap(object["findings"] as? [[String: Any]])
        var scores: [String: Double] = [:]
        for finding in findings {
            if let id = finding["analyzerID"] as? String {
                scores[id] = finding["score"] as? Double ?? 0
            }
        }
        return (status, scores)
    }

    func testReportRunsThePluginAlongsideTheBuiltInChecks() async throws {
        let example = try setUpExample()
        let result = try await run(["report", example.image, "--config", example.config], in: example.root)
        XCTAssertEqual(result.status, 0)
        XCTAssertGreaterThan(result.findings["example.flatregions"] ?? 0, 0)
        XCTAssertNotNil(result.findings["ela"], "the built-in checks still run")
        XCTAssertNil(result.findings["example.clipping"], "an audio detector has nothing to examine in an image")
    }

    func testAPluginDetectorRunsOnItsOwnByName() async throws {
        let example = try setUpExample()
        let result = try await run(["example.flatregions", example.image, "--config", example.config], in: example.root)
        XCTAssertEqual(result.status, 0)
        XCTAssertEqual(Array(result.findings.keys), ["example.flatregions"])
    }

    func testThePluginsOptionOverridesTheConfiguredDirectory() async throws {
        let example = try setUpExample()
        let config = example.root.appendingPathComponent("elsewhere.yaml")
        try "plugins:\n  directory: /nonexistent/plugins\n  isolation: in-process\n".write(to: config, atomically: true, encoding: .utf8)
        let result = try await run(["example.flatregions", example.image, "--config", config.path, "--plugins", example.plugins], in: example.root)
        XCTAssertEqual(result.status, 0)
        XCTAssertEqual(Array(result.findings.keys), ["example.flatregions"])
    }

    func testDisableTurnsOffPluginAndBuiltInDetectors() async throws {
        let example = try setUpExample()
        let result = try await run(["report", example.image, "--config", example.config, "--disable", "example.flatregions,ELA"], in: example.root)
        XCTAssertEqual(result.status, 0)
        XCTAssertNil(result.findings["example.flatregions"])
        XCTAssertNil(result.findings["ela"])
        XCTAssertNotNil(result.findings["clone"])

        let unknown = try await run(["report", example.image, "--config", example.config, "--disable", "nosuch.detector"], in: example.root)
        XCTAssertEqual(unknown.status, 1)
        let itself = try await run(["example.flatregions", example.image, "--config", example.config, "--disable", "example.flatregions"], in: example.root)
        XCTAssertEqual(itself.status, 1)
    }

    func testNoPluginsRunsTheBuiltInChecksOnly() async throws {
        let example = try setUpExample()
        let result = try await run(["report", example.image, "--config", example.config, "--no-plugins"], in: example.root)
        XCTAssertEqual(result.status, 0)
        XCTAssertNil(result.findings["example.flatregions"])
        XCTAssertNotNil(result.findings["ela"])

        let byName = try await run(["example.flatregions", example.image, "--config", example.config, "--no-plugins"], in: example.root)
        XCTAssertEqual(byName.status, 1, "without plugins it's an unknown command")
        let both = try await run(["report", example.image, "--config", example.config, "--no-plugins", "--plugins", example.plugins], in: example.root)
        XCTAssertEqual(both.status, 1)
    }

    func testADetectorAskedForTheWrongKindOfFileIsAnError() async throws {
        let example = try setUpExample()
        let result = try await run(["example.clipping", example.image, "--config", example.config], in: example.root)
        XCTAssertEqual(result.status, 1)

        let set = PluginLoader.load(config: PluginsConfig(directory: example.plugins, isolation: .inProcess), environment: [:])
        let clipping = try XCTUnwrap(set.detectors.first { $0.identifier == "example.clipping" })
        XCTAssertEqual(CLI.pluginInputProblem(clipping, accepts: [.image], file: "flat.bmp", kind: "an image"),
                       "example.clipping (plugin Flat Regions (example)) examines audio input, and \"flat.bmp\" is an image.")
        XCTAssertNil(CLI.pluginInputProblem(clipping, accepts: [.video, .audio], file: "clip.mp4", kind: "a video"))
    }

    func testTheDetectorsListingShowsBuiltInAndPluginDetectors() throws {
        let example = try setUpExample()
        let set = PluginLoader.load(config: PluginsConfig(directory: example.plugins, disabled: ["example.clipping"], isolation: .inProcess),
                                    environment: [:], disabled: ["example.flatregions"])
        let rows = DetectorsCommand.rows(plugins: set, disabled: ["example.flatregions", "prnu"])
        XCTAssertEqual(rows.map(\.identifier), CLI.builtInDetectorIDs + ["example.flatregions", "example.clipping"])

        let prnu = try XCTUnwrap(rows.first { $0.identifier == "prnu" })
        XCTAssertEqual(prnu.source, "built-in")
        XCTAssertEqual(prnu.status, "off (--disable)")
        let flat = try XCTUnwrap(rows.first { $0.identifier == "example.flatregions" })
        XCTAssertEqual(flat.source, "plugin Flat Regions (example) 1.0.0")
        XCTAssertEqual(flat.inputs, "image, video frames")
        XCTAssertEqual(flat.status, "off (--disable)")
        XCTAssertEqual(flat.name, "the flat-region check (example plugin)")
        let clipping = try XCTUnwrap(rows.first { $0.identifier == "example.clipping" })
        XCTAssertEqual(clipping.inputs, "audio")
        XCTAssertEqual(clipping.status, "off (plugins.disabled)")
        XCTAssertEqual(rows.first { $0.identifier == "gop" }?.inputs, "video")

        let report = DetectorsCommand.report(plugins: set, disabled: [])
        XCTAssertTrue(report.contains("Plugins directory: \(example.plugins)"), report)
    }

    // MARK: - Option parsing, no plugin library needed

    private func parsed(_ options: [String: String] = [:], flags: Set<String> = []) -> CLI.ParsedArguments {
        CLI.ParsedArguments(positionals: [], flags: flags, options: options)
    }

    func testDisableParsesACommaSeparatedList() throws {
        XCTAssertEqual(try CLI.disabledDetectors(parsed()), [])
        XCTAssertEqual(try CLI.disabledDetectors(parsed(["--disable": " PRNU, cfa ,,example.clipping"])), ["prnu", "cfa", "example.clipping"])
        XCTAssertThrowsError(try CLI.disabledDetectors(parsed(["--disable": " , "])))
        XCTAssertThrowsError(try CLI.disabledDetectors(parsed(flags: ["--disable"])))
    }

    func testDisabledChecksAreTakenOutOfTheRun() throws {
        let empty = PluginSet.empty
        XCTAssertNil(try CLI.applyingDisabled([], to: nil, plugins: empty))
        XCTAssertEqual(try CLI.applyingDisabled([], to: ["ela"], plugins: empty), ["ela"])

        let run = try XCTUnwrap(try CLI.applyingDisabled(["prnu", "gop"], to: nil, plugins: empty))
        XCTAssertEqual(run, Set(CLI.builtInDetectorIDs).subtracting(["prnu", "gop"]))
        XCTAssertEqual(try CLI.applyingDisabled(["prnu"], to: ["ela"], plugins: empty), ["ela"])

        XCTAssertThrowsError(try CLI.applyingDisabled(["nosuch"], to: nil, plugins: empty)) { error in
            XCTAssertEqual("\(error)", "--disable: there's no detector \"nosuch\"; run `forensiclens-cli detectors` to list them.")
        }
        XCTAssertThrowsError(try CLI.applyingDisabled(["ela"], to: ["ela"], plugins: empty)) { error in
            XCTAssertEqual("\(error)", "ela is both the command and listed in --disable.")
        }
    }

    func testWithoutAPluginsDirectoryNothingIsLoadedOrLogged() throws {
        let set = try CLI.loadPlugins(parsed(), config: .default, log: false)
        // CI runners have no ~/.forensiclens/plugins; a developer machine might.
        if set.directory == nil {
            XCTAssertTrue(set.plugins.isEmpty)
            XCTAssertTrue(set.logLines.isEmpty)
        }
        XCTAssertTrue(try CLI.loadPlugins(parsed(flags: ["--no-plugins"]), config: .default).detectors.isEmpty)
        XCTAssertThrowsError(try CLI.loadPlugins(parsed(["--plugins": "/tmp/x"], flags: ["--no-plugins"]), config: .default))
    }
}
