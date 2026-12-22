import XCTest
import ForensicLens
import AudioForensics
import VideoForensics
import ForensicLensPluginAPI
@testable import ForensicLensPlugins

/// The example plugin's audio detector on a decoded track: its time ranges
/// reach the report's timeline and narrative the way a built-in audio
/// check's do. No FFmpeg needed: the track is synthesized here, and handed
/// to the plugin exactly as `AudioTrackAnalyzer` hands it decoded audio.
final class PluginMediaIntegrationTests: XCTestCase {
    private var directories: [URL] = []

    override func tearDown() {
        for directory in directories { try? FileManager.default.removeItem(at: directory) }
    }

    private func loadExample() throws -> PluginSet {
        let library = try PluginTestSupport.library("ExampleFlatRegionsPlugin")
        let manifest = try Data(contentsOf: PluginIntegrationTests.exampleDirectory.appendingPathComponent(PluginManifest.fileName))
        let directory = try PluginTestSupport.pluginsDirectory([("flatregions", manifest, library)])
        directories.append(directory)
        let set = PluginLoader.load(config: PluginsConfig(directory: directory.path, timeout: 30), environment: [:],
                                    hostExecutable: PluginTestSupport.hostExecutable)
        XCTAssertEqual(set.problems, [])
        return set
    }

    /// Two seconds of a quiet tone at 8 kHz, pinned at full scale from 1.0 s to 1.2 s.
    static func clippedTrack() -> AudioSignal {
        let rate = 8000
        var samples = (0..<(2 * rate)).map { Float(0.3 * sin(2 * Double.pi * 440 * Double($0) / Double(rate))) }
        for index in rate..<(rate + rate / 5) {
            samples[index] = 1
        }
        return AudioSignal(samples: samples, sampleRate: rate)
    }

    static let metadata = AudioMetadata(formatName: "wav", codec: "pcm_s16le", sampleRate: 8000, channels: 1, duration: 2)

    func testOnlyTheAudioDetectorBecomesAnAudioCheck() throws {
        let set = try loadExample()
        XCTAssertEqual(set.audioChecks().map(\.identifier), ["example.clipping"])
        XCTAssertEqual(set.frameAnalyzers().map(\.identifier), ["example.flatregions"])
    }

    func testClippedStretchesReachTheTimelineAndNarrative() throws {
        let set = try loadExample()
        let check = try XCTUnwrap(set.audioChecks().first)
        let finding = check.analyze(Self.clippedTrack(), metadata: Self.metadata)

        XCTAssertEqual(finding.analyzerID, "example.clipping")
        XCTAssertEqual(finding.summary, "1 clipped stretch(es), 0.20 s in all.")
        let ranges = finding.indicators.flatMap(\.timeRanges)
        XCTAssertEqual(ranges.count, 1)
        XCTAssertEqual(ranges.first?.start ?? -1, 1.0, accuracy: 0.001)
        XCTAssertEqual(ranges.first?.end ?? -1, 1.2, accuracy: 0.001)

        // Explained and laid out exactly as AudioAnalyzer does it.
        let catalog = set.catalog(adding: AudioDetectors.catalog)
        let explained = ReportExplainer(catalog: catalog, subject: .audio).explain(SuspicionScorer().score([finding]))
        let timeline = VideoTimeline.build(findings: explained.findings, frames: [], duration: 2)
        let segment = try XCTUnwrap(timeline.segments.first { $0.analyzerIDs.contains("example.clipping") })
        XCTAssertEqual(segment.timeRange.start, 1.0, accuracy: 0.001)
        XCTAssertEqual(segment.timeRange.end, 1.2, accuracy: 0.001)

        let contribution = try XCTUnwrap(explained.confidence?.contributions.first { $0.analyzerID == "example.clipping" })
        XCTAssertEqual(contribution.status, .flagged)
        XCTAssertEqual(contribution.reliability, 0.25, accuracy: 0.0001)

        let key = try XCTUnwrap(explained.explanation?.keyFindings.first { $0.analyzerIDs == ["example.clipping"] })
        XCTAssertTrue(key.text.hasPrefix("The clipping check (example plugin) found a"), key.text)
        XCTAssertTrue(key.text.contains("When:"), key.text)
        XCTAssertEqual(key.timeRanges.count, 1)
    }

    func testACleanTrackAndAnEmptyOneAreReportedAsSuch() throws {
        let set = try loadExample()
        let check = try XCTUnwrap(set.audioChecks().first)

        let tone = AudioSignal(samples: (0..<8000).map { Float(0.3 * sin(Double($0) / 10)) }, sampleRate: 8000)
        let clean = check.analyze(tone, metadata: Self.metadata)
        XCTAssertEqual(clean.score, 0)
        XCTAssertEqual(DetectorStatus.classify(clean), .clean)

        let short = AudioSignal(samples: [Float](repeating: 0.1, count: 400), sampleRate: 8000)
        XCTAssertEqual(DetectorStatus.classify(check.analyze(short, metadata: Self.metadata)), .notApplicable)

        let empty = AudioSignal(samples: [], sampleRate: 8000)
        XCTAssertEqual(DetectorStatus.classify(check.analyze(empty, metadata: Self.metadata)), .notApplicable)
    }

    func testAudioCheckExtrasRunAfterTheBuiltInChecks() throws {
        let set = try loadExample()
        let analyzer = AudioTrackAnalyzer(tools: FFmpegTools(ffmpeg: URL(fileURLWithPath: "/nonexistent/ffmpeg"), ffprobe: URL(fileURLWithPath: "/nonexistent/ffprobe")),
                                          config: .default, extraChecks: set.audioChecks())
        XCTAssertEqual(analyzer.enabledChecks(), AudioFindings.allIDs + ["example.clipping"])
        XCTAssertEqual(analyzer.enabledChecks(only: ["example.clipping"]), ["example.clipping"])
    }
}
