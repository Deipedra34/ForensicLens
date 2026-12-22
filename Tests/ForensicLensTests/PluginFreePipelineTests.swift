import XCTest
import ImageDecoding
import AudioForensics
import VideoForensics
@testable import ForensicLens
@testable import ForensicLensPlugins
@testable import forensiclens_cli

/// Without plugins, nothing changes: the pipelines get no extra analyzers,
/// the catalogs are the built-in ones, and a report is identical to one
/// from an engine that has never heard of plugins. This is what a build
/// without a plugins directory -- most of them -- runs.
final class PluginFreePipelineTests: XCTestCase {
    func testAnEmptyPluginSetAddsNothing() {
        let empty = PluginSet.empty
        XCTAssertTrue(empty.imageAnalyzers().isEmpty)
        XCTAssertTrue(empty.frameAnalyzers().isEmpty)
        XCTAssertTrue(empty.audioChecks().isEmpty)
        XCTAssertTrue(empty.logLines.isEmpty)
        XCTAssertNil(empty.directory)
        XCTAssertEqual(empty.catalog().profiles, DetectorCatalog.builtIn.profiles)
        XCTAssertEqual(empty.catalog().wordings, DetectorCatalog.builtIn.wordings)
        XCTAssertEqual(empty.videoCatalog.profiles, VideoDetectors.catalog.profiles)
        XCTAssertEqual(empty.audioCatalog.wordings, AudioDetectors.catalog.wordings)
    }

    func testAReportIsTheSameWithAnEmptyPluginSet() throws {
        let image = ImageData(rawBytes: [], pixels: try Fixtures.noiseBuffer(width: 96, height: 96, seed: 21), format: .bmp)
        let plain = ForensicLensEngine(config: .default)
        let empty = PluginSet.empty
        let withPlugins = ForensicLensEngine(config: .default, additionalAnalyzers: empty.imageAnalyzers(), catalog: empty.imageCatalog)

        XCTAssertEqual(withPlugins.availableAnalyzerIDs, ForensicLensEngine.builtInAnalyzerIDs)
        XCTAssertEqual(plain.availableAnalyzerIDs, ForensicLensEngine.builtInAnalyzerIDs)
        XCTAssertEqual(withPlugins.run(on: image), plain.run(on: image))
    }

    func testAnExtraAnalyzerCanNeverReplaceABuiltInOne() throws {
        struct Impostor: Analyzer {
            let identifier = "ela"
            let displayName = "Not really ELA"
            func analyze(_ image: ImageData, config: ForensicLensConfig) throws -> AnalyzerFinding {
                AnalyzerFinding(analyzerID: identifier, score: 100, summary: "Impostor.", indicators: [])
            }
        }
        let engine = ForensicLensEngine(config: .default, additionalAnalyzers: [Impostor()])
        XCTAssertEqual(engine.availableAnalyzerIDs, ForensicLensEngine.builtInAnalyzerIDs)
        let image = ImageData(rawBytes: [], pixels: try Fixtures.noiseBuffer(width: 64, height: 64, seed: 2), format: .bmp)
        let ela = try XCTUnwrap(engine.run(on: image, only: ["ela"]).findings.first)
        XCTAssertNotEqual(ela.summary, "Impostor.")
    }

    func testTheCLIRunsEverythingAsBeforeWhenNothingIsDisabled() throws {
        let none = CLI.ParsedArguments(positionals: [], flags: ["--no-plugins"], options: [:])
        let plugins = try CLI.loadPlugins(none, config: .default)
        XCTAssertTrue(plugins.detectors.isEmpty)
        XCTAssertNil(try CLI.applyingDisabled(CLI.disabledDetectors(none), to: nil, plugins: plugins))
        XCTAssertEqual(try CLI.applyingDisabled([], to: ["clone"], plugins: plugins), ["clone"])
    }

    func testTheMediaAnalyzersDefaultToNoExtrasAndTheBuiltInCatalogs() {
        let tools = FFmpegTools(ffmpeg: URL(fileURLWithPath: "/nonexistent/ffmpeg"), ffprobe: URL(fileURLWithPath: "/nonexistent/ffprobe"))
        let video = VideoAnalyzer(config: .default, videoConfig: .default, tools: tools)
        XCTAssertTrue(video.extraFrameAnalyzers.isEmpty)
        XCTAssertTrue(video.extraAudioChecks.isEmpty)
        XCTAssertEqual(video.catalog.profiles, VideoDetectors.catalog.profiles)

        let audio = AudioAnalyzer(config: .default, audioConfig: .default, tools: tools)
        XCTAssertTrue(audio.extraChecks.isEmpty)
        XCTAssertEqual(audio.catalog.wordings, AudioDetectors.catalog.wordings)
        XCTAssertEqual(AudioTrackAnalyzer(tools: tools, config: .default).enabledChecks(), AudioFindings.allIDs)
    }
}
