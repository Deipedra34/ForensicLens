import Foundation
import Testing
import Vapor
import VaporTesting
@testable import ForensicLensServer

/// A real video through the asynchronous flow: encoded with the installed
/// FFmpeg, uploaded, analyzed by the video pipeline, and its report fetched.
///
/// Needs FFmpeg, as the CLI's end-to-end video tests do: without it this is
/// skipped, unless FORENSICLENS_REQUIRE_FFMPEG=1 (as in CI), which makes a
/// missing FFmpeg fail it instead.
@Suite struct AsyncVideoEndToEndTests {
    static var ffmpeg: String? {
        let environment = ProcessInfo.processInfo.environment
        if let configured = environment["FORENSICLENS_FFMPEG_PATH"] {
            return FileManager.default.isExecutableFile(atPath: configured) ? configured : nil
        }
        for directory in (environment["PATH"] ?? "").split(separator: ":") {
            let candidate = "\(directory)/ffmpeg"
            if FileManager.default.isExecutableFile(atPath: candidate) { return candidate }
        }
        return nil
    }

    static var shouldRun: Bool {
        ffmpeg != nil || ProcessInfo.processInfo.environment["FORENSICLENS_REQUIRE_FFMPEG"] == "1"
    }

    @Test(.enabled(if: shouldRun, "FFmpeg isn't installed"))
    func aVideoIsAnalyzedAsynchronously() async throws {
        let ffmpeg = try #require(Self.ffmpeg, "FFmpeg is required (FORENSICLENS_REQUIRE_FFMPEG=1) but wasn't found")
        let video = try Self.encodeVideo(with: ffmpeg)

        try await withServer { client, context in
            let accepted = try await client.upload(MultipartUpload(filename: "clip.mp4", bytes: video), to: "analyze/async")
            #expect(accepted.status == .accepted)
            let job = try accepted.content.decode(JobStatusResponse.self)
            #expect(job.kind == .video)

            let finished = try await client.waitForJob(job.statusURL, timeout: 300)
            #expect(finished.status == .complete, "\(finished.error ?? "")")
            let reportURL = try #require(finished.reportURL)

            let report = try await client.sendRequest(.GET, reportURL)
            #expect(report.status == .ok)
            #expect(report.headers.first(name: "X-ForensicLens-Media-Kind") == "video")
            let object = try #require(try JSONSerialization.jsonObject(with: Data(buffer: report.body)) as? [String: Any])
            let sampling = try #require(object["sampling"] as? [String: Any])
            #expect((sampling["analyzedFrames"] as? Int ?? 0) > 0)
            #expect(object["report"] != nil)
            #expect(TestFiles.uploadsLeft(in: context).isEmpty)
        }
    }

    /// Two seconds of a slow pan across a noisy 128x96 gradient at 24 fps,
    /// MPEG-4 Part 2 in MP4 (FFmpeg's built-in encoder, present in every
    /// build): the same kind of clip the CLI's video tests analyze.
    static func encodeVideo(with ffmpeg: String) throws -> [UInt8] {
        let directory = TestFiles.temporaryDirectory("video")
        defer { try? FileManager.default.removeItem(at: directory) }
        let raw = directory.appendingPathComponent("frames.raw")
        let output = directory.appendingPathComponent("clip.mp4")

        let width = 128, height = 96
        var state: UInt64 = 11
        var frames = [UInt8]()
        frames.reserveCapacity(48 * width * height * 3)
        for index in 0..<48 {
            for y in 0..<height {
                for x in 0..<width {
                    state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                    let base = 60.0 + 100.0 * Double((x + index) % width) / Double(width) + 30.0 * Double(y) / Double(height)
                    let value = Int(base) + Int((state >> 33) % 5) - 2
                    frames += [UInt8(clamping: value), UInt8(clamping: value - 10), UInt8(clamping: value + 10)]
                }
            }
        }
        try Data(frames).write(to: raw)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: ffmpeg)
        process.arguments = ["-v", "error", "-nostdin", "-y", "-f", "rawvideo", "-pix_fmt", "rgb24", "-s", "\(width)x\(height)", "-r", "24",
                             "-i", raw.path, "-c:v", "mpeg4", "-g", "12", "-bf", "0", "-sc_threshold", "1000000000", "-q:v", "4",
                             "-pix_fmt", "yuv420p", output.path]
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw TestFailure("ffmpeg couldn't encode the test video (exit \(process.terminationStatus))")
        }
        return [UInt8](try Data(contentsOf: output))
    }
}

struct TestFailure: Error, CustomStringConvertible {
    let description: String

    init(_ description: String) {
        self.description = description
    }
}
