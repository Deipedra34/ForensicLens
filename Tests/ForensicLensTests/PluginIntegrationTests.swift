import XCTest
import ForensicLens
import ImageDecoding
import ForensicLensPluginAPI
@testable import ForensicLensPlugins

/// The example plugin (Examples/FlatRegionsPlugin), loaded from its real
/// manifest and library, all the way through a report: its finding, the
/// calibrated confidence it feeds with the reliability its manifest
/// declares, and the narrative in its manifest's wording.
final class PluginIntegrationTests: XCTestCase {
    private var directories: [URL] = []

    override func tearDown() {
        for directory in directories { try? FileManager.default.removeItem(at: directory) }
    }

    static var exampleDirectory: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Examples/FlatRegionsPlugin")
    }

    /// The example plugin, installed in a fresh plugins directory and loaded.
    func loadExample(isolation: PluginsConfig.Isolation = .process, disabled: [String] = []) throws -> PluginSet {
        let library = try PluginTestSupport.library("ExampleFlatRegionsPlugin")
        let manifest = try Data(contentsOf: Self.exampleDirectory.appendingPathComponent(PluginManifest.fileName))
        let directory = try PluginTestSupport.pluginsDirectory([("flatregions", manifest, library)])
        directories.append(directory)
        let config = PluginsConfig(directory: directory.path, disabled: disabled, timeout: 30, isolation: isolation)
        let set = PluginLoader.load(config: config, environment: [:], hostExecutable: PluginTestSupport.hostExecutable)
        XCTAssertEqual(set.problems, [])
        return set
    }

    /// Noise everywhere but a 48x48 mid-gray square at (32, 32): nine
    /// untextured 16x16 blocks out of 64.
    static func imageWithFlatSquare() throws -> ImageData {
        let noise = try Fixtures.noiseBuffer(width: 128, height: 128, seed: 5)
        var pixels = noise.pixels
        for y in 32..<80 {
            for x in 32..<80 {
                for channel in 0..<3 {
                    pixels[(y * 128 + x) * 3 + channel] = 128
                }
            }
        }
        return ImageData(rawBytes: [], pixels: try PixelBuffer(width: 128, height: 128, channels: 3, pixels: pixels), format: .bmp)
    }

    func testTheExampleManifestIsValidAndMatchesItsLibrary() throws {
        let set = try loadExample()
        XCTAssertEqual(set.plugins.map(\.name), ["Flat Regions (example)"])
        XCTAssertEqual(set.detectors.map(\.identifier), ["example.flatregions", "example.clipping"])
        XCTAssertEqual(set.detectors(for: .image).map(\.identifier), ["example.flatregions"])
        XCTAssertEqual(set.detectors(for: .video).map(\.identifier), ["example.flatregions"])
        XCTAssertEqual(set.detectors(for: .audio).map(\.identifier), ["example.clipping"])
        XCTAssertEqual(set.logLines, ["Plugin loaded: Flat Regions (example) 1.0.0 by ForensicLens examples -- example.flatregions, example.clipping"])
    }

    func testTheFlatRegionFindingReachesTheReportConfidenceAndNarrative() throws {
        let set = try loadExample()
        var config = ForensicLensConfig.default
        config.report.narrative = true
        config.report.narrativeVerbosity = .full
        let engine = ForensicLensEngine(config: config, additionalAnalyzers: set.imageAnalyzers(), catalog: set.catalog())
        XCTAssertTrue(engine.availableAnalyzerIDs.contains("example.flatregions"))

        let report = engine.run(on: try Self.imageWithFlatSquare(), only: ["example.flatregions"])

        // The finding, with the flat square as three runs of blocks.
        let finding = try XCTUnwrap(report.findings.first { $0.analyzerID == "example.flatregions" })
        XCTAssertEqual(finding.score, 20 + 300 * 9.0 / 64.0, accuracy: 0.001)
        XCTAssertEqual(finding.summary, "9 of 64 blocks (14.1%) have no texture at all.")
        XCTAssertEqual(finding.indicators.flatMap(\.regions), [
            Region(x: 32, y: 32, width: 48, height: 16),
            Region(x: 32, y: 48, width: 48, height: 16),
            Region(x: 32, y: 64, width: 48, height: 16),
        ])

        // The calibrated confidence counts it, with the manifest's reliability.
        let confidence = try XCTUnwrap(report.confidence)
        let contribution = try XCTUnwrap(confidence.contributions.first { $0.analyzerID == "example.flatregions" })
        XCTAssertEqual(contribution.status, .flagged)
        XCTAssertEqual(contribution.reliability, 0.35, accuracy: 0.0001)
        XCTAssertGreaterThan(contribution.evidence, 0)
        XCTAssertEqual(confidence.assessedDetectors, 1)
        XCTAssertGreaterThan(confidence.score, 0)

        // The narrative speaks of it in the manifest's words.
        let explanation = try XCTUnwrap(report.explanation)
        let key = try XCTUnwrap(explanation.keyFindings.first { $0.analyzerIDs == ["example.flatregions"] })
        XCTAssertTrue(key.text.hasPrefix("The flat-region check (example plugin) found a"), key.text)
        XCTAssertTrue(key.text.contains("Part of the image is perfectly uniform"), key.text)
        // The manifest says it localizes, so its regions are named; touching
        // blocks are merged into the square they make up.
        XCTAssertEqual(key.regions, [Region(x: 32, y: 32, width: 48, height: 48)])
        XCTAssertTrue(explanation.caveats.joined(separator: " ").contains("Heavily compressed or denoised images"), "\(explanation.caveats)")
        let walkthrough = try XCTUnwrap(explanation.walkthrough.first { $0.analyzerID == "example.flatregions" })
        XCTAssertEqual(walkthrough.name, "the flat-region check (example plugin)")
        XCTAssertEqual(walkthrough.status, .flagged)
        XCTAssertTrue(walkthrough.text.contains("looks for blocks with no texture at all"), walkthrough.text)
    }

    func testBothIsolationModesGiveTheSameFinding() throws {
        let image = try Self.imageWithFlatSquare()
        var findings: [AnalyzerFinding] = []
        for isolation in [PluginsConfig.Isolation.process, .inProcess] {
            let set = try loadExample(isolation: isolation)
            let analyzer = try XCTUnwrap(set.imageAnalyzers().first)
            findings.append(try analyzer.analyze(image, config: .default))
        }
        XCTAssertEqual(findings.count, 2)
        XCTAssertEqual(findings.first, findings.last)
    }

    func testACleanImageAndATinyOneGetCleanAndNotApplicableFindings() throws {
        let set = try loadExample()
        let analyzer = try XCTUnwrap(set.imageAnalyzers().first)

        let noise = ImageData(rawBytes: [], pixels: try Fixtures.noiseBuffer(width: 64, height: 64, seed: 9), format: .bmp)
        let clean = try analyzer.analyze(noise, config: .default)
        XCTAssertEqual(clean.score, 0)
        XCTAssertEqual(DetectorStatus.classify(clean), .clean)

        let tiny = ImageData(rawBytes: [], pixels: try Fixtures.noiseBuffer(width: 20, height: 20, seed: 9), format: .bmp)
        let notApplicable = try analyzer.analyze(tiny, config: .default)
        XCTAssertEqual(notApplicable.summary, "The image is smaller than 32x32 pixels; not applicable.")
        XCTAssertEqual(DetectorStatus.classify(notApplicable), .notApplicable)

        let undecoded = ImageData(rawBytes: [0xFF, 0xD8, 0xFF, 0xD9], pixels: nil, format: .jpeg)
        XCTAssertEqual(DetectorStatus.classify(try analyzer.analyze(undecoded, config: .default)), .notApplicable)
    }

    func testADisabledExampleDetectorIsLoadedButDoesntRun() throws {
        let set = try loadExample(disabled: ["example.flatregions"])
        XCTAssertTrue(set.imageAnalyzers().isEmpty)
        XCTAssertEqual(set.detectors(for: .audio).map(\.identifier), ["example.clipping"])
        XCTAssertEqual(set.logLines, ["Plugin loaded: Flat Regions (example) 1.0.0 by ForensicLens examples -- example.flatregions (disabled), example.clipping"])
    }
}
