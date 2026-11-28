import XCTest
import ForensicLens
import ImageDecoding
@testable import VideoForensics

/// The whole video pipeline on a real file: a losslessly encoded clip whose
/// frames 12-17 come from a different (simulated) camera than frames 0-11,
/// decoded by FFmpeg, sampled, analyzed, and explained. The spliced segment
/// has to show up on the timeline at the right time.
final class VideoSpliceEndToEndTests: XCTestCase {
    private let size = 256
    private let fps = 6

    /// 18 frames at 6 fps: sensor A for 0-11 (0.0-2.0 s), sensor B for
    /// 12-17 (2.0-3.0 s), a different scene in every frame.
    private func splicedClip(in directory: URL, tools: FFmpegTools) throws -> URL {
        let sensorA = Fixtures.sensorPattern(width: size, height: size, seed: 7)
        let sensorB = Fixtures.sensorPattern(width: size, height: size, seed: 8)
        let frames = try (0..<18).map { index in
            try Fixtures.simulatedCapture(width: size, height: size, sensor: index < 12 ? sensorA : sensorB, sceneSeed: index + 1, noiseSeed: 900 + UInt64(index))
        }
        let clip = directory.appendingPathComponent("spliced.mkv")
        try VideoFixtures.encode(frames, fps: fps, to: clip, codec: VideoFixtures.lossless, tools: tools)
        return clip
    }

    private func analyzer(tools: FFmpegTools, frameAnalyzers: [String] = ["noiselevel"]) -> VideoAnalyzer {
        VideoAnalyzer(config: .default, videoConfig: VideoConfig(sampleEveryFrames: 1, maximumFrames: 100, frameAnalyzers: frameAnalyzers), tools: tools)
    }

    func testASplicedSegmentIsFlaggedOnTheTimeline() throws {
        let tools = try VideoFixtures.tools()
        let directory = try VideoFixtures.temporaryDirectory("splice")
        defer { try? FileManager.default.removeItem(at: directory) }
        let video = try analyzer(tools: tools).analyze(path: try splicedClip(in: directory, tools: tools).path)

        // What was read.
        XCTAssertEqual(video.container, .matroska)
        XCTAssertEqual(video.metadata.codec, "ffv1")
        XCTAssertEqual(video.metadata.width, size)
        XCTAssertEqual(video.sampling.totalFrames, 18)
        XCTAssertEqual(video.sampling.analyzedFrames, 18, "every frame sampled and decoded")
        XCTAssertEqual(video.frames.map(\.frameNumber), Array(0..<18))
        XCTAssertEqual(try XCTUnwrap(video.frames.last).time, 17.0 / 6, accuracy: 0.01)

        // The cross-frame sensor-noise check finds the splice, at the right time.
        let findings = video.report.findings
        let temporal = try XCTUnwrap(findings.first { $0.analyzerID == "prnutemporal" })
        XCTAssertEqual(DetectorStatus.classify(temporal), .flagged, temporal.summary)
        let range = try XCTUnwrap(temporal.indicators.first?.timeRanges.first)
        XCTAssertEqual(range.firstFrame, 12)
        XCTAssertEqual(range.lastFrame, 17)
        XCTAssertEqual(range.start, 2, accuracy: 0.01)
        XCTAssertEqual(range.end, 3, accuracy: 0.01)

        // ... and the timeline shows it. (Per-frame checks that flag an
        // overlapping frame would share the segment, so it can only be wider.)
        let segment = try XCTUnwrap(video.timeline.segments.first { $0.analyzerIDs.contains("prnutemporal") })
        XCTAssertLessThanOrEqual(segment.timeRange.start, 2.01)
        XCTAssertGreaterThanOrEqual(segment.timeRange.end, 2.99)
        XCTAssertTrue(segment.observations.contains { $0.hasPrefix("[prnutemporal] 6 sampled frames from 2.0 s to 3.0 s (frames 12-17)") }, "\(segment.observations)")

        // Lossless FFV1 is intra-only with clean timestamps: nothing for the
        // encoding-structure check, which still reports what it saw.
        let gop = try XCTUnwrap(findings.first { $0.analyzerID == "gop" })
        XCTAssertEqual(DetectorStatus.classify(gop), .clean, gop.summary)
        XCTAssertEqual(video.encoding?.intraOnly, true)

        // The calibrated confidence and the narrative speak about the video.
        let confidence = try XCTUnwrap(video.report.confidence)
        XCTAssertGreaterThan(confidence.score, 0)
        XCTAssertTrue(confidence.contributions.contains { $0.analyzerID == "prnutemporal" && $0.status == .flagged })
        let explanation = try XCTUnwrap(video.report.explanation)
        XCTAssertTrue(explanation.headline.contains("video"), explanation.headline)
        XCTAssertTrue(explanation.keyFindings.contains { $0.analyzerIDs == ["prnutemporal"] && $0.text.contains("When: from 2.0 s to 3.0 s (frames 12-17)") },
                      "\(explanation.keyFindings.map(\.text))")

        // Text and JSON renderings carry the timeline.
        let text = VideoReportTextRenderer.render(video)
        XCTAssertTrue(text.hasPrefix("ForensicLens Video Report"))
        XCTAssertTrue(text.contains("checks could examine this video"))
        XCTAssertTrue(text.contains("prnutemporal (peak "), text)
        XCTAssertTrue(text.contains("  - [prnutemporal] 6 sampled frames from 2.0 s to 3.0 s (frames 12-17)"), text)
        let decoded = try JSONDecoder().decode(VideoReport.self, from: JSONEncoder().encode(video))
        XCTAssertEqual(decoded, video)
    }

    func testAnUnsplicedClipIsConsistent() throws {
        let tools = try VideoFixtures.tools()
        let directory = try VideoFixtures.temporaryDirectory("consistent")
        defer { try? FileManager.default.removeItem(at: directory) }
        let sensor = Fixtures.sensorPattern(width: size, height: size, seed: 7)
        let frames = try (0..<12).map { try Fixtures.simulatedCapture(width: size, height: size, sensor: sensor, sceneSeed: $0 + 1, noiseSeed: 300 + UInt64($0)) }
        let clip = directory.appendingPathComponent("camera.mkv")
        try VideoFixtures.encode(frames, fps: fps, to: clip, codec: VideoFixtures.lossless, tools: tools)

        let video = try analyzer(tools: tools, frameAnalyzers: []).analyze(path: clip.path)
        let temporal = try XCTUnwrap(video.report.findings.first { $0.analyzerID == "prnutemporal" })
        XCTAssertEqual(DetectorStatus.classify(temporal), .clean, temporal.summary)
        XCTAssertTrue(video.timeline.segments.isEmpty, "\(video.timeline.segments)")
        XCTAssertTrue(video.frames.isEmpty, "no image checks asked for: frames are decoded for the noise comparison only")
    }

    func testSamplingFollowsTheConfiguredRate() throws {
        let tools = try VideoFixtures.tools()
        let directory = try VideoFixtures.temporaryDirectory("sampling")
        defer { try? FileManager.default.removeItem(at: directory) }
        let clip = try splicedClip(in: directory, tools: tools)

        let everySecond = VideoAnalyzer(config: .default, videoConfig: VideoConfig(sampleEverySeconds: 1, frameAnalyzers: ["noiselevel"], crossFramePRNU: false), tools: tools)
        let video = try everySecond.analyze(path: clip.path)
        XCTAssertEqual(video.frames.map(\.frameNumber), [0, 6, 12])
        XCTAssertEqual(video.sampling.rule, "every 1.0 s")

        let capped = VideoAnalyzer(config: .default, videoConfig: VideoConfig(sampleEveryFrames: 1, maximumFrames: 4, frameAnalyzers: ["noiselevel"], crossFramePRNU: false), tools: tools)
        XCTAssertEqual(try capped.analyze(path: clip.path).frames.map(\.frameNumber), [0, 5, 11, 17])

        let scaled = VideoAnalyzer(config: .default, videoConfig: VideoConfig(sampleEveryFrames: 9, maximumFrameDimension: 128, frameAnalyzers: ["noiselevel"], crossFramePRNU: false), tools: tools)
        let small = try scaled.analyze(path: clip.path)
        XCTAssertEqual(small.sampling.frameWidth, 128)
        XCTAssertEqual(small.frames.count, 2)
    }
}
