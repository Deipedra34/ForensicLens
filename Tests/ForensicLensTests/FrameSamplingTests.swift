import XCTest
import ForensicLens
@testable import VideoForensics

/// Which frames get sampled, how `ffmpeg` is asked for them, and how the
/// tools are found -- all without running FFmpeg.
final class FrameSamplingTests: XCTestCase {
    /// Ten seconds at 30 fps.
    private let tenSeconds = (0..<300).map { Double($0) / 30 }

    // MARK: - Sampling plan

    func testSamplingEveryKSeconds() throws {
        let plan = FrameSamplingPlan(times: tenSeconds, everyFrames: 0, everySeconds: 2, maximumFrames: 12)
        XCTAssertEqual(plan.frameNumbers, [0, 60, 120, 180, 240])
        XCTAssertEqual(plan.frameTimes, [0, 2, 4, 6, 8])
        XCTAssertEqual(plan.totalFrames, 300)
        XCTAssertEqual(plan.duration, 10, accuracy: 1e-9, "the last frame lasts one frame interval")
        XCTAssertEqual(plan.rule, "every 2.0 s")

        XCTAssertEqual(plan.representedRange(ofSample: 0), TimeRange(start: 0, end: 2, firstFrame: 0, lastFrame: 59))
        let last = try XCTUnwrap(plan.representedRange(ofSample: 4))
        XCTAssertEqual(last.start, 8, accuracy: 1e-9)
        XCTAssertEqual(last.end, 10, accuracy: 1e-9)
        XCTAssertEqual(last.lastFrame, 299)
        XCTAssertNil(plan.representedRange(ofSample: 5))
    }

    func testSamplingEveryNthFrameTakesPrecedence() {
        let plan = FrameSamplingPlan(times: tenSeconds, everyFrames: 30, everySeconds: 2, maximumFrames: 100)
        XCTAssertEqual(plan.frameNumbers, Array(stride(from: 0, to: 300, by: 30)))
        XCTAssertEqual(plan.rule, "every 30th frame")
        XCTAssertEqual(FrameSamplingPlan(times: tenSeconds, everyFrames: 1, everySeconds: 2, maximumFrames: 1000).frameNumbers.count, 300)
    }

    func testTheCapSpreadsFramesOverTheWholeVideo() {
        let plan = FrameSamplingPlan(times: tenSeconds, everyFrames: 1, everySeconds: 2, maximumFrames: 12)
        XCTAssertEqual(plan.frameNumbers.count, 12)
        XCTAssertEqual(plan.frameNumbers.first, 0)
        XCTAssertEqual(plan.frameNumbers.last, 299, "the end of the video is covered, not just its start")
        XCTAssertEqual(plan.frameNumbers, plan.frameNumbers.sorted())
        XCTAssertTrue(plan.rule.hasSuffix("capped at 12 frames spread over the whole video"), plan.rule)
        XCTAssertEqual(FrameSamplingPlan(times: tenSeconds, everyFrames: 1, everySeconds: 2, maximumFrames: 1).frameNumbers, [0])
    }

    func testGapsAndStartOffsetsInTheTimestamps() {
        // A capture with a pause between 1 s and 5 s, starting at 10 s.
        let plan = FrameSamplingPlan(times: [10, 10.5, 11, 15, 15.5, 16], everyFrames: 0, everySeconds: 2, maximumFrames: 12)
        XCTAssertEqual(plan.frameNumbers, [0, 3, 5])
        XCTAssertEqual(plan.frameTimes, [0, 5, 6], "measured from the first frame")

        let empty = FrameSamplingPlan(times: [], everyFrames: 0, everySeconds: 2, maximumFrames: 12)
        XCTAssertTrue(empty.frameNumbers.isEmpty)
        XCTAssertEqual(empty.duration, 0)
    }

    func testOrdinals() {
        XCTAssertEqual([1, 2, 3, 4, 11, 12, 13, 22, 101].map(FrameSamplingPlan.ordinal), ["1st", "2nd", "3rd", "4th", "11th", "12th", "13th", "22nd", "101st"])
    }

    // MARK: - ffmpeg arguments

    func testFramesAreScaledDownOnlyWhenAsked() {
        XCTAssertTrue(FrameExtractor.outputSize(width: 1920, height: 1080, maximumDimension: 1280) == (1280, 720))
        XCTAssertTrue(FrameExtractor.outputSize(width: 1080, height: 1920, maximumDimension: 960) == (540, 960))
        XCTAssertTrue(FrameExtractor.outputSize(width: 640, height: 480, maximumDimension: 1280) == (640, 480))
        XCTAssertTrue(FrameExtractor.outputSize(width: 3840, height: 2160, maximumDimension: 0) == (3840, 2160))
    }

    func testFfmpegIsAskedForExactlyThePlannedFrames() {
        let modern = FrameExtractor.arguments(input: "file:/v.mp4", streamIndex: 1, frameNumbers: [0, 60], sourceSize: (640, 480), outputSize: (640, 480), ffmpegMajorVersion: 6)
        XCTAssertEqual(modern, ["-v", "error", "-nostdin", "-noautorotate", "-i", "file:/v.mp4", "-map", "0:1", "-vf", "select='eq(n\\,0)+eq(n\\,60)'",
                                "-fps_mode", "passthrough", "-frames:v", "2", "-pix_fmt", "rgb24", "-f", "rawvideo", "pipe:1"])

        let older = FrameExtractor.arguments(input: "file:/v.mp4", streamIndex: 0, frameNumbers: [5], sourceSize: (1920, 1080), outputSize: (1280, 720), ffmpegMajorVersion: 4)
        XCTAssertTrue(older.contains("select='eq(n\\,5)',scale=1280:720:flags=area"), "\(older)")
        XCTAssertTrue(older.contains("-vsync"), "FFmpeg 4 and 5 predate -fps_mode")
        XCTAssertFalse(older.contains("-fps_mode"))

        let gitBuild = FrameExtractor.arguments(input: "file:/v.mp4", streamIndex: 0, frameNumbers: [0], sourceSize: (8, 8), outputSize: (8, 8), ffmpegMajorVersion: nil)
        XCTAssertTrue(gitBuild.contains("-fps_mode"), "a build from git is taken to be recent")
    }

    func testVersionLinesParse() {
        XCTAssertEqual(FFmpegTools.majorVersion(fromVersionLine: "ffmpeg version 6.1.1-3ubuntu5 Copyright (c) 2000-2023 the FFmpeg developers"), 6)
        XCTAssertEqual(FFmpegTools.majorVersion(fromVersionLine: "ffmpeg version 4.4.2-0ubuntu0.22.04.1"), 4)
        XCTAssertEqual(FFmpegTools.majorVersion(fromVersionLine: "ffmpeg version n7.0.2"), 7)
        XCTAssertNil(FFmpegTools.majorVersion(fromVersionLine: "ffmpeg version N-113444-g0a5e2dc"))
        XCTAssertNil(FFmpegTools.majorVersion(fromVersionLine: "something else"))
    }

    func testReadingWholeFramesOffAPipe() throws {
        let pipe = Pipe()
        pipe.fileHandleForWriting.write(Data((0..<10).map { UInt8($0) }))
        try pipe.fileHandleForWriting.close()
        let reader = pipe.fileHandleForReading
        XCTAssertEqual(try FrameExtractor.read(exactly: 4, from: reader), [0, 1, 2, 3])
        XCTAssertEqual(try FrameExtractor.read(exactly: 4, from: reader), [4, 5, 6, 7])
        XCTAssertNil(try FrameExtractor.read(exactly: 4, from: reader), "a partial frame at the end is dropped")
    }

    // MARK: - Finding the tools

    #if !os(Windows)
    private func fakeToolDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("fake-ffmpeg-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for tool in ["ffmpeg", "ffprobe"] {
            let path = directory.appendingPathComponent(tool).path
            XCTAssertTrue(FileManager.default.createFile(atPath: path, contents: Data("#!/bin/sh\nexit 0\n".utf8)))
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
        }
        return directory
    }

    func testToolsAreFoundFromConfigEnvironmentOrPath() throws {
        let directory = try fakeToolDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let ffmpeg = directory.appendingPathComponent("ffmpeg").path
        let ffprobe = directory.appendingPathComponent("ffprobe").path

        let fromConfig = try FFmpegTools.locate(configuredPath: directory.path, environment: [:])
        XCTAssertEqual(fromConfig.ffmpeg.path, ffmpeg)
        XCTAssertEqual(fromConfig.ffprobe.path, ffprobe, "the ffprobe next to the chosen ffmpeg")

        let fromEnvironment = try FFmpegTools.locate(environment: [FFmpegTools.ffmpegEnvironmentKey: ffmpeg])
        XCTAssertEqual(fromEnvironment.ffmpeg.path, ffmpeg)
        XCTAssertEqual(fromEnvironment.ffprobe.path, ffprobe)

        let fromPath = try FFmpegTools.locate(environment: ["PATH": "/nonexistent:\(directory.path)"])
        XCTAssertEqual(fromPath.ffmpeg.path, ffmpeg, "PATH is searched before the usual install locations")
    }

    func testAnExplicitPathThatHoldsNoToolIsAnError() throws {
        let directory = try fakeToolDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        XCTAssertThrowsError(try FFmpegTools.locate(configuredPath: "/nonexistent/ffmpeg", environment: [:])) { error in
            guard case .ffmpegUnavailable(let message)? = error as? VideoForensicsError else { return XCTFail("\(error)") }
            XCTAssertTrue(message.contains("video.ffmpegPath points at /nonexistent/ffmpeg"), message)
            XCTAssertTrue("\(error)".contains("install FFmpeg"), "the description says what to do")
        }
        XCTAssertThrowsError(try FFmpegTools.locate(environment: [FFmpegTools.ffmpegEnvironmentKey: directory.path, FFmpegTools.ffprobeEnvironmentKey: "/nonexistent/ffprobe"])) { error in
            guard case .ffmpegUnavailable(let message)? = error as? VideoForensicsError else { return XCTFail("\(error)") }
            XCTAssertTrue(message.hasPrefix(FFmpegTools.ffprobeEnvironmentKey), message)
        }
    }
    #endif
}
