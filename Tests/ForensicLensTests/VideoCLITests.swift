import XCTest
import ForensicLens
import ImageDecoding
@testable import VideoForensics
@testable import forensiclens_cli

/// Video files on the command line: recognized automatically, sampled per
/// the video options, and rejected clearly where an option or command
/// doesn't fit the input.
final class VideoCLITests: XCTestCase {
    private func parsed(_ options: [String: String] = [:], flags: Set<String> = []) -> CLI.ParsedArguments {
        CLI.ParsedArguments(positionals: ["clip.mp4"], flags: flags, options: options)
    }

    func testTheFormatsCommandListsVideoAndAudioAndFFmpeg() {
        let report = FormatsCommand.report()
        for expected in ["Video and audio formats", "MP4", ".mp4 .m4v", "Matroska", ".mkv", "WAV", ".wav", "MP3", ".mp3", "M4A", ".m4a", "FLAC", "Ogg"] {
            XCTAssertTrue(report.contains(expected), "missing \"\(expected)\" in:\n\(report)")
        }
        let ffmpegLine = report.split(separator: "\n").first { $0.hasPrefix("FFmpeg") }.map(String.init) ?? ""
        if VideoFixtures.ffmpegRequired {
            XCTAssertTrue(ffmpegLine.contains("found: ffmpeg version"), ffmpegLine)
        } else {
            XCTAssertTrue(ffmpegLine.contains("found: ") || ffmpegLine.contains("NOT AVAILABLE"), ffmpegLine)
        }
    }

    func testVideoOptionsOverrideTheConfigSection() throws {
        let fromFile = try ConfigLoader.parse("video:\n  sampleEveryFrames: 30\n  maximumFrames: 20\n")
        let config = try CLI.applyingVideoOptions(parsed(["--sample-every": "0.5", "--max-frame-size": "720", "--ffmpeg": "/opt/ffmpeg/bin"]), to: fromFile)
        let video = try VideoConfig.from(config)
        XCTAssertEqual(video.sampleEverySeconds, 0.5)
        XCTAssertEqual(video.sampleEveryFrames, 0, "--sample-every switches back to time-based sampling")
        XCTAssertEqual(video.maximumFrames, 20, "the file's other settings stay")
        XCTAssertEqual(video.maximumFrameDimension, 720)
        XCTAssertEqual(video.ffmpegPath, "/opt/ffmpeg/bin")

        let byFrames = try VideoConfig.from(CLI.applyingVideoOptions(parsed(["--sample-every-frames": "10", "--max-frames": "50"]), to: .default))
        XCTAssertEqual(byFrames.sampleEveryFrames, 10)
        XCTAssertEqual(byFrames.maximumFrames, 50)
        XCTAssertEqual(try CLI.applyingVideoOptions(parsed(), to: .default), .default, "no options, no change")
    }

    func testBadVideoOptionValuesAreErrors() throws {
        XCTAssertThrowsError(try CLI.applyingVideoOptions(parsed(flags: ["--max-frames"]), to: .default)) { error in
            XCTAssertTrue("\(error)".contains("--max-frames requires a value"), "\(error)")
        }
        let config = try CLI.applyingVideoOptions(parsed(["--max-frames": "lots"]), to: .default)
        XCTAssertThrowsError(try VideoConfig.from(config)) { error in
            XCTAssertTrue("\(error)".contains("video.maximumFrames must be a whole number"), "\(error)")
        }
    }

    func testVideoOnlyCommandsAndOptionsRejectImages() async throws {
        let directory = try VideoFixtures.temporaryDirectory("cli-image")
        defer { try? FileManager.default.removeItem(at: directory) }
        let image = directory.appendingPathComponent("photo.ppm").path
        try Data(ImageEncoder.encodePPM(Fixtures.noiseBuffer(width: 48, height: 48, seed: 3))).write(to: URL(fileURLWithPath: image))
        let config = directory.appendingPathComponent("missing.yaml").path

        let gopOnImage = await CLI.run(arguments: ["forensiclens-cli", "gop", image, "--config", config])
        XCTAssertEqual(gopOnImage, 1)
        let temporalOnImage = await CLI.run(arguments: ["forensiclens-cli", "prnutemporal", image, "--config", config])
        XCTAssertEqual(temporalOnImage, 1)
        let samplingOnImage = await CLI.run(arguments: ["forensiclens-cli", "report", image, "--sample-every", "1", "--config", config])
        XCTAssertEqual(samplingOnImage, 1)
        let plainImage = await CLI.run(arguments: ["forensiclens-cli", "noiselevel", image, "--config", config])
        XCTAssertEqual(plainImage, 0, "images work exactly as before")
    }

    func testAVideoWithoutFFmpegFailsInsteadOfBeingReadAsAnImage() async throws {
        let directory = try VideoFixtures.temporaryDirectory("cli-noffmpeg")
        defer { try? FileManager.default.removeItem(at: directory) }
        let movie = directory.appendingPathComponent("clip.mp4")
        try Data([0, 0, 0, 0x18] + Array("ftypisom".utf8) + [0, 0, 2, 0] + Array("isomavc1".utf8)).write(to: movie)
        let config = directory.appendingPathComponent("missing.yaml").path
        let exitCode = await CLI.run(arguments: ["forensiclens-cli", "report", movie.path, "--ffmpeg", "/nonexistent/ffmpeg", "--config", config])
        XCTAssertEqual(exitCode, 1)
    }

    func testVideoCommandsRunOnARealClip() async throws {
        let tools = try VideoFixtures.tools()
        let directory = try VideoFixtures.temporaryDirectory("cli-video")
        defer { try? FileManager.default.removeItem(at: directory) }
        let clip = directory.appendingPathComponent("clip.mp4")
        try VideoFixtures.encode(try VideoFixtures.panningFrames(count: 48), fps: 24, to: clip, codec: VideoFixtures.mpeg4(), tools: tools)
        let config = directory.appendingPathComponent("missing.yaml").path
        let ffmpegDirectory = tools.ffmpeg.deletingLastPathComponent().path

        for arguments in [
            ["report", clip.path, "--max-frames", "2"],
            ["report", clip.path, "--json", "--sample-every-frames", "24", "--narrative", "full"],
            ["gop", clip.path],
            ["prnutemporal", clip.path, "--sample-every", "0.5"],
            ["noiselevel", clip.path, "--max-frames", "1", "--json"],
        ] {
            let exitCode = await CLI.run(arguments: ["forensiclens-cli"] + arguments + ["--config", config, "--ffmpeg", ffmpegDirectory])
            XCTAssertEqual(exitCode, 0, "\(arguments)")
        }
        let html = await CLI.run(arguments: ["forensiclens-cli", "report", clip.path, "--html-report", directory.appendingPathComponent("r.html").path, "--config", config])
        XCTAssertEqual(html, 1, "HTML reports are for images")
        let badRate = await CLI.run(arguments: ["forensiclens-cli", "report", clip.path, "--sample-every", "0", "--config", config])
        XCTAssertEqual(badRate, 1)
    }
}
