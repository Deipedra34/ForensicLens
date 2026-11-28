import XCTest
import ForensicLens
@testable import VideoForensics

/// The encoding-structure check and error handling on real files encoded
/// by FFmpeg: a regularly encoded clip, one with a keyframe forced in
/// mid-GOP (what restarting an encoder at an inserted segment leaves), and
/// files that aren't usable videos at all.
final class VideoEncodingEndToEndTests: XCTestCase {
    private func gopOnly(_ tools: FFmpegTools) -> VideoAnalyzer {
        VideoAnalyzer(config: .default, videoConfig: VideoConfig(frameAnalyzers: [], crossFramePRNU: false), tools: tools)
    }

    func testARegularlyEncodedClipHasARegularStructure() throws {
        let tools = try VideoFixtures.tools()
        let directory = try VideoFixtures.temporaryDirectory("gop-clean")
        defer { try? FileManager.default.removeItem(at: directory) }
        let clip = directory.appendingPathComponent("clean.mp4")
        try VideoFixtures.encode(try VideoFixtures.panningFrames(count: 96), fps: 24, to: clip, codec: VideoFixtures.mpeg4(), tools: tools)

        let video = try gopOnly(tools).analyze(path: clip.path)
        XCTAssertEqual(video.container, .mp4)
        XCTAssertEqual(video.metadata.codec, "mpeg4")
        XCTAssertEqual(try XCTUnwrap(video.metadata.frameRate), 24, accuracy: 0.01)
        let encoding = try XCTUnwrap(video.encoding)
        XCTAssertEqual(encoding.packetCount, 96)
        XCTAssertEqual(encoding.regularKeyframeInterval, 12)
        XCTAssertEqual(encoding.keyframeCount, 8)
        XCTAssertFalse(encoding.usesFrameReordering)

        let gop = try XCTUnwrap(video.report.findings.first { $0.analyzerID == "gop" })
        XCTAssertEqual(DetectorStatus.classify(gop), .clean, gop.summary)
        XCTAssertEqual(video.sampling.analyzedFrames, 0, "the encoding structure alone needs no decoded frame")
        XCTAssertTrue(video.frames.isEmpty)
    }

    func testAKeyframeForcedMidStreamIsFlaggedAtItsTime() throws {
        let tools = try VideoFixtures.tools()
        let directory = try VideoFixtures.temporaryDirectory("gop-forced")
        defer { try? FileManager.default.removeItem(at: directory) }
        let clip = directory.appendingPathComponent("forced.mp4")
        // Frame 30 (1.25 s) falls halfway through the third group of pictures.
        try VideoFixtures.encode(try VideoFixtures.panningFrames(count: 96), fps: 24, to: clip, codec: VideoFixtures.mpeg4(extraArguments: ["-force_key_frames", "1.25"]), tools: tools)

        let video = try gopOnly(tools).analyze(path: clip.path)
        let gop = try XCTUnwrap(video.report.findings.first { $0.analyzerID == "gop" })
        XCTAssertEqual(DetectorStatus.classify(gop), .flagged, gop.summary)
        let anomaly = try XCTUnwrap(gop.indicators.first { !$0.timeRanges.isEmpty })
        let range = try XCTUnwrap(anomaly.timeRanges.first)
        XCTAssertLessThanOrEqual(range.start, 1.26, anomaly.message)
        XCTAssertGreaterThan(range.end, 1.25, anomaly.message)
        // Whether the encoder restarts its keyframe count at a forced keyframe
        // (an early keyframe at frame 30) or keeps it (a short run of
        // irregular spacing around it) differs between FFmpeg versions;
        // either way the anomaly covers 1.25 s.
        XCTAssertTrue(anomaly.message.contains("frame 30") || anomaly.message.hasPrefix("From frame 24"), anomaly.message)

        let segment = try XCTUnwrap(video.timeline.segments.first)
        XCTAssertEqual(segment.analyzerIDs, ["gop"])
        let explanation = try XCTUnwrap(video.report.explanation)
        XCTAssertTrue(explanation.keyFindings.contains { $0.analyzerIDs == ["gop"] && $0.text.hasPrefix("The encoding-structure check found") }, "\(explanation.keyFindings.map(\.text))")
    }

    func testFilesThatArentUsableVideosFailWithAClearError() throws {
        let tools = try VideoFixtures.tools()
        let directory = try VideoFixtures.temporaryDirectory("broken")
        defer { try? FileManager.default.removeItem(at: directory) }
        let analyzer = VideoAnalyzer(config: .default, videoConfig: .default, tools: tools)

        // Garbage with a video extension.
        let garbage = directory.appendingPathComponent("garbage.mp4")
        try Data((0..<4096).map { UInt8(truncatingIfNeeded: $0 &* 7 &+ 3) }).write(to: garbage)
        XCTAssertThrowsError(try analyzer.analyze(path: garbage.path)) { error in
            guard case .probeFailed(let message)? = error as? VideoForensicsError else { return XCTFail("\(error)") }
            XCTAssertTrue(message.hasPrefix(garbage.path), message)
        }

        // A real MP4 cut off halfway (its index is written at the end).
        let clip = directory.appendingPathComponent("whole.mp4")
        try VideoFixtures.encode(try VideoFixtures.panningFrames(count: 48), fps: 24, to: clip, codec: VideoFixtures.mpeg4(), tools: tools)
        let bytes = try Data(contentsOf: clip)
        let truncated = directory.appendingPathComponent("truncated.mp4")
        try bytes.prefix(bytes.count / 2).write(to: truncated)
        XCTAssertThrowsError(try analyzer.analyze(path: truncated.path)) { error in
            XCTAssertNotNil(error as? VideoForensicsError, "\(error)")
            XCTAssertFalse("\(error)".isEmpty)
        }

        // Audio only.
        let audio = directory.appendingPathComponent("audio.mkv")
        let made = try FFmpegTools.run(tools.ffmpeg, arguments: ["-v", "error", "-nostdin", "-y", "-f", "lavfi", "-i", "anullsrc=r=8000:cl=mono", "-t", "1", "-c:a", "pcm_s16le", audio.path])
        XCTAssertEqual(made.status, 0, made.stderr)
        XCTAssertThrowsError(try analyzer.analyze(path: audio.path)) { error in
            guard case .noVideoStream(let message)? = error as? VideoForensicsError else { return XCTFail("\(error)") }
            XCTAssertTrue(message.contains("no video stream (audio)"), message)
        }

        // Missing file.
        XCTAssertThrowsError(try analyzer.analyze(path: directory.appendingPathComponent("missing.mp4").path)) { error in
            XCTAssertEqual(error as? VideoForensicsError, .probeFailed("\(directory.appendingPathComponent("missing.mp4").path): no such file"))
        }
    }

    func testTheDecoderIsReportedForReproducibility() throws {
        let tools = try VideoFixtures.tools()
        let line = try XCTUnwrap(tools.versionLine())
        XCTAssertTrue(line.hasPrefix("ffmpeg version "), line)
        XCTAssertFalse(line.contains("Copyright"))
    }
}
