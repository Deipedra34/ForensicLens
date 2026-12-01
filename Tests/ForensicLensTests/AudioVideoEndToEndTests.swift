import XCTest
import ForensicLens
import AudioForensics
@testable import VideoForensics

/// A video whose soundtrack has a stretch of another recording cut in at
/// 1.4 s -- and whose picture was re-encoded with a keyframe forced at the
/// same moment, as an editor exporting the cut would. The audio checks must
/// flag the cut on the video's timeline, next to the video finding.
final class AudioVideoEndToEndTests: XCTestCase {
    private let rate = AudioFixtures.sampleRate

    private func editedClip(in directory: URL, tools: FFmpegTools) throws -> URL {
        let clip = directory.appendingPathComponent("edited.mkv")
        try VideoFixtures.encode(try VideoFixtures.panningFrames(count: 96), fps: 24, audio: AudioFixtures.splicedTake(), sampleRate: rate, to: clip,
                                 videoCodec: VideoFixtures.mpeg4(extraArguments: ["-force_key_frames", "1.375"]),
                                 audioCodec: ["-c:a", "pcm_s16le"], tools: tools)
        return clip
    }

    /// The encoding-structure check plus the audio checks; no frame is decoded.
    private func analyzer(_ tools: FFmpegTools, audio: AudioConfig = .default) -> VideoAnalyzer {
        VideoAnalyzer(config: .default, videoConfig: VideoConfig(frameAnalyzers: [], crossFramePRNU: false), tools: tools, audioConfig: audio)
    }

    func testAnAudioSpliceIsFlaggedOnTheVideoTimeline() throws {
        let tools = try VideoFixtures.tools()
        let directory = try VideoFixtures.temporaryDirectory("audio-video")
        defer { try? FileManager.default.removeItem(at: directory) }
        let video = try analyzer(tools).analyze(path: try editedClip(in: directory, tools: tools).path)

        // The audio track was found and decoded.
        let audio = try XCTUnwrap(video.audio)
        XCTAssertNil(video.audioSkipped)
        XCTAssertEqual(audio.metadata.codec, "pcm_s16le")
        XCTAssertEqual(audio.metadata.sampleRate, rate)
        XCTAssertEqual(audio.analyzedDuration, 4, accuracy: 0.05)
        XCTAssertEqual(audio.findings.map(\.analyzerID), ["audiosplice", "audiocodec", "audionoise"])

        // The cut, at its time.
        let findings = video.report.findings
        let splice = try XCTUnwrap(findings.first { $0.analyzerID == "audiosplice" })
        XCTAssertEqual(DetectorStatus.classify(splice), .flagged, splice.summary)
        let cut = try XCTUnwrap(splice.indicators.first?.timeRanges.first)
        XCTAssertEqual((cut.start + cut.end) / 2, 1.4, accuracy: 0.005)

        // The other recording's background.
        let noise = try XCTUnwrap(findings.first { $0.analyzerID == "audionoise" })
        XCTAssertEqual(DetectorStatus.classify(noise), .flagged, noise.summary)
        let stretch = try XCTUnwrap(noise.indicators.first?.timeRanges.first)
        XCTAssertEqual(stretch.start, 1.5, accuracy: 1e-9)
        XCTAssertEqual(stretch.end, 2.5, accuracy: 1e-9)

        // The video's own trace of the edit, and the timeline putting them together.
        let gop = try XCTUnwrap(findings.first { $0.analyzerID == "gop" })
        XCTAssertEqual(DetectorStatus.classify(gop), .flagged, gop.summary)
        let segment = try XCTUnwrap(video.timeline.segments.first { $0.analyzerIDs.contains("audiosplice") })
        XCTAssertTrue(segment.analyzerIDs.contains("gop"), "\(segment.analyzerIDs)")
        XCTAssertTrue(segment.timeRange.start <= 1.4 && segment.timeRange.end >= 1.4)

        // Independent traces agreeing on one moment earn the agreement boost.
        let confidence = try XCTUnwrap(video.report.confidence)
        XCTAssertTrue(confidence.timelineAgreements.contains { $0.applied && Set($0.analyzerIDs).isSuperset(of: ["gop", "audiosplice"]) },
                      "\(confidence.timelineAgreements)")
        let explanation = try XCTUnwrap(video.report.explanation)
        XCTAssertTrue(explanation.keyFindings.first?.text.contains("the waveform continuity check") ?? false, "\(explanation.keyFindings.map(\.text))")

        // Text and JSON carry the audio track.
        let text = VideoReportTextRenderer.render(video)
        XCTAssertTrue(text.contains("Audio track: pcm_s16le, 48000 Hz, 1 channel"), text)
        XCTAssertTrue(text.contains("[audiosplice] A break in the waveform at 1.4 s"), text)
        XCTAssertEqual(try JSONDecoder().decode(VideoReport.self, from: JSONEncoder().encode(video)), video)
    }

    func testAudioChecksCanBeTurnedOffOrRunAlone() throws {
        let tools = try VideoFixtures.tools()
        let directory = try VideoFixtures.temporaryDirectory("audio-video-config")
        defer { try? FileManager.default.removeItem(at: directory) }
        let clip = try editedClip(in: directory, tools: tools).path

        let withoutAudio = try analyzer(tools, audio: AudioConfig(enabled: false)).analyze(path: clip)
        XCTAssertNil(withoutAudio.audio)
        XCTAssertFalse(withoutAudio.report.findings.contains { AudioFindings.allIDs.contains($0.analyzerID) })

        let spliceOnly = try analyzer(tools).analyze(path: clip, only: ["audiosplice"])
        XCTAssertEqual(spliceOnly.report.findings.map(\.analyzerID), ["audiosplice"])
        XCTAssertEqual(spliceOnly.sampling.analyzedFrames, 0)
    }

    func testAVideoWithoutSoundHasNoAudioSection() throws {
        let tools = try VideoFixtures.tools()
        let directory = try VideoFixtures.temporaryDirectory("silent-video")
        defer { try? FileManager.default.removeItem(at: directory) }
        let clip = directory.appendingPathComponent("silent.mp4")
        try VideoFixtures.encode(try VideoFixtures.panningFrames(count: 48), fps: 24, to: clip, codec: VideoFixtures.mpeg4(), tools: tools)
        let video = try analyzer(tools).analyze(path: clip.path)
        XCTAssertNil(video.audio)
        XCTAssertNil(video.audioSkipped)
        XCTAssertFalse(VideoReportTextRenderer.render(video).contains("Audio track"))
    }

    func testAnUndecodableTrackIsSkippedWithAReason() {
        // No FFmpeg needed: nothing is run.
        let tools = FFmpegTools(ffmpeg: URL(fileURLWithPath: "/unused/ffmpeg"), ffprobe: URL(fileURLWithPath: "/unused/ffprobe"))
        let failed = AudioTrackAnalyzer(tools: tools, config: .default).failedFindings(VideoForensicsError.decodeFailed("x.mkv: corrupt audio"))
        XCTAssertEqual(failed.map(\.analyzerID), ["audiosplice", "audiocodec", "audionoise"])
        XCTAssertEqual(failed.map(DetectorStatus.classify), [.failed, .failed, .failed])
        XCTAssertTrue(failed[0].summary.contains("corrupt audio"))
    }
}
