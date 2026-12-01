import XCTest
import ForensicLens
import ImageDecoding
import AudioForensics
@testable import VideoForensics
@testable import forensiclens_cli

/// Standalone audio files, encoded by the installed FFmpeg: a cut-in
/// stretch of another recording in a WAV, a stretch encoded at a lower MP3
/// bitrate inside an MP3 file, a whole AAC file re-encoded from a
/// low-quality one, and the command line around them.
final class AudioFileEndToEndTests: XCTestCase {
    private let rate = AudioFixtures.sampleRate

    private func analyzer(_ tools: FFmpegTools) -> AudioAnalyzer {
        AudioAnalyzer(config: .default, audioConfig: .default, tools: tools)
    }

    /// Native AAC with perceptual noise substitution off, so noise is coded
    /// as noise rather than as a cheap description of it.
    private func aac(_ bitrate: String) -> [String] {
        ["-c:a", "aac", "-b:a", bitrate, "-aac_pns", "0"]
    }

    func testACutInAWavFileIsFound() throws {
        let tools = try VideoFixtures.tools()
        let directory = try VideoFixtures.temporaryDirectory("audio-wav")
        defer { try? FileManager.default.removeItem(at: directory) }
        let take = directory.appendingPathComponent("take.wav")
        try VideoFixtures.encodeAudio(AudioFixtures.splicedTake(), sampleRate: rate, to: take, codec: ["-c:a", "pcm_s16le"], tools: tools)

        let report = try analyzer(tools).analyze(path: take.path)
        XCTAssertEqual(report.container, .wav)
        XCTAssertEqual(report.audio.metadata.codec, "pcm_s16le")
        let splice = try XCTUnwrap(report.report.findings.first { $0.analyzerID == "audiosplice" })
        XCTAssertEqual(DetectorStatus.classify(splice), .flagged)
        XCTAssertEqual(report.timeline.segments.first?.timeRange.start ?? 0, 1.38, accuracy: 0.005)
        XCTAssertEqual(DetectorStatus.classify(try XCTUnwrap(report.report.findings.first { $0.analyzerID == "audionoise" })), .flagged)

        let explanation = try XCTUnwrap(report.report.explanation)
        XCTAssertTrue(explanation.headline.contains("recording"), explanation.headline)
        let text = AudioReportTextRenderer.render(report)
        XCTAssertTrue(text.hasPrefix("ForensicLens Audio Report"))
        XCTAssertTrue(text.contains("checks could examine this recording"), text)
        XCTAssertTrue(text.contains("Analyzed 4.0 s at 48000 Hz, mixed to mono"), text)
        XCTAssertEqual(try JSONDecoder().decode(AudioReport.self, from: JSONEncoder().encode(report)), report)
    }

    func testAnUneditedRecordingIsClean() throws {
        let tools = try VideoFixtures.tools()
        let directory = try VideoFixtures.temporaryDirectory("audio-clean")
        defer { try? FileManager.default.removeItem(at: directory) }
        let take = directory.appendingPathComponent("clean.flac")
        let recording = AudioFixtures.recording(frequency: 440, amplitude: 0.2, noise: 0.003, duration: 4, seed: 51)
        try VideoFixtures.encodeAudio(recording, sampleRate: rate, to: take, codec: ["-c:a", "flac"], tools: tools)

        let report = try analyzer(tools).analyze(path: take.path)
        XCTAssertEqual(report.container, .flac)
        for id in ["audiosplice", "audionoise"] {
            let finding = try XCTUnwrap(report.report.findings.first { $0.analyzerID == id })
            XCTAssertEqual(DetectorStatus.classify(finding), .clean, finding.summary)
        }
        XCTAssertTrue(report.timeline.segments.isEmpty, "\(report.timeline.segments)")
    }

    /// Whether this FFmpeg build includes `encoder` (LAME, for one, is optional).
    private func hasEncoder(_ encoder: String, _ tools: FFmpegTools) throws -> Bool {
        let result = try FFmpegTools.run(tools.ffmpeg, arguments: ["-hide_banner", "-encoders"])
        return String(decoding: result.stdout, as: UTF8.self).contains(" \(encoder) ")
    }

    private func mp3(_ bitrate: String) -> [String] {
        ["-c:a", "libmp3lame", "-b:a", bitrate]
    }

    func testAStretchEncodedAtALowerBitrateShowsThroughALaterEncode() throws {
        let tools = try VideoFixtures.tools()
        guard try hasEncoder("libmp3lame", tools) else {
            throw XCTSkip("this FFmpeg build has no MP3 encoder (libmp3lame)")
        }
        let directory = try VideoFixtures.temporaryDirectory("audio-mp3")
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = AudioFixtures.noise(sigma: 0.1, count: rate * 8, seed: 52)

        // The same audio encoded as MP3 at 128 and at 32 kbit/s -- LAME
        // low-passes each at its own bitrate's bandwidth -- decoded back...
        let high = directory.appendingPathComponent("high.mp3")
        let low = directory.appendingPathComponent("low.mp3")
        try VideoFixtures.encodeAudio(source, sampleRate: rate, to: high, codec: mp3("128k"), tools: tools)
        try VideoFixtures.encodeAudio(source, sampleRate: rate, to: low, codec: mp3("32k"), tools: tools)
        let highSamples = try VideoFixtures.decodeAudio(high, sampleRate: rate, tools: tools)
        let lowSamples = try VideoFixtures.decodeAudio(low, sampleRate: rate, tools: tools)
        let length = min(highSamples.count, lowSamples.count)
        XCTAssertGreaterThan(length, rate * 7)

        // ... the 32 kbit/s version of 3-5 s edited in, and the result encoded again at 128.
        let edited = Array(highSamples[0..<(3 * rate)]) + Array(lowSamples[(3 * rate)..<(5 * rate)]) + Array(highSamples[(5 * rate)..<length])
        let final = directory.appendingPathComponent("edited.mp3")
        try VideoFixtures.encodeAudio(edited, sampleRate: rate, to: final, codec: mp3("128k"), tools: tools)

        let report = try analyzer(tools).analyze(path: final.path)
        XCTAssertEqual(report.container, .mp3)
        let codec = try XCTUnwrap(report.report.findings.first { $0.analyzerID == "audiocodec" })
        XCTAssertEqual(DetectorStatus.classify(codec), .flagged, codec.summary)
        let bandwidth = try XCTUnwrap(codec.indicators.first { $0.message.contains("different quality setting") }, "\(codec.indicators.map(\.message))")
        let range = try XCTUnwrap(bandwidth.timeRanges.first)
        XCTAssertEqual(range.start, 3, accuracy: 1)
        XCTAssertEqual(range.end, 5, accuracy: 1)
    }

    func testAFileEncodedFromALowQualityOneIsCaught() throws {
        let tools = try VideoFixtures.tools()
        let directory = try VideoFixtures.temporaryDirectory("audio-transcode")
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = AudioFixtures.noise(sigma: 0.1, count: rate * 6, seed: 53)
        // 16 kbit/s leaves a bandwidth well under what 192 kbit/s keeps, on
        // every FFmpeg version's AAC encoder.
        let low = directory.appendingPathComponent("low.m4a")
        try VideoFixtures.encodeAudio(source, sampleRate: rate, to: low, codec: aac("16k"), tools: tools)
        let upscaled = directory.appendingPathComponent("upscaled.m4a")
        try VideoFixtures.encodeAudio(try VideoFixtures.decodeAudio(low, sampleRate: rate, tools: tools), sampleRate: rate, to: upscaled, codec: aac("192k"), tools: tools)

        let report = try analyzer(tools).analyze(path: upscaled.path)
        let codec = try XCTUnwrap(report.report.findings.first { $0.analyzerID == "audiocodec" })
        XCTAssertTrue(codec.indicators.contains { $0.message.contains("encoded from a lower-quality file") }, "\(codec.indicators.map(\.message)) / bit rate \(String(describing: report.audio.metadata.bitRate))")
    }

    func testAnUnreadableAudioFileFailsClearly() throws {
        let tools = try VideoFixtures.tools()
        let directory = try VideoFixtures.temporaryDirectory("audio-corrupt")
        defer { try? FileManager.default.removeItem(at: directory) }
        let garbage = directory.appendingPathComponent("garbage.wav")
        try Data((0..<4096).map { UInt8(truncatingIfNeeded: $0 &* 13 &+ 5) }).write(to: garbage)
        XCTAssertThrowsError(try analyzer(tools).analyze(path: garbage.path)) { error in
            XCTAssertNotNil(error as? VideoForensicsError, "\(error)")
        }
        XCTAssertThrowsError(try analyzer(tools).analyze(path: directory.appendingPathComponent("missing.wav").path)) { error in
            guard case .probeFailed? = error as? VideoForensicsError else { return XCTFail("\(error)") }
        }
    }

    // MARK: - Command line

    func testAudioOptionsOverrideTheConfig() throws {
        let parsed = CLI.ParsedArguments(positionals: ["take.wav"], flags: [], options: ["--max-audio-duration": "30"])
        XCTAssertEqual(try AudioConfig.from(CLI.applyingAudioOptions(parsed, to: .default)).maximumDuration, 30)
        XCTAssertEqual(try CLI.applyingAudioOptions(CLI.ParsedArguments(positionals: [], flags: [], options: [:]), to: .default), .default)
        XCTAssertThrowsError(try CLI.applyingAudioOptions(CLI.ParsedArguments(positionals: [], flags: ["--max-audio-duration"], options: [:]), to: .default))
    }

    func testAudioCommandsOnTheCommandLine() async throws {
        let directory = try VideoFixtures.temporaryDirectory("audio-cli")
        defer { try? FileManager.default.removeItem(at: directory) }
        let config = directory.appendingPathComponent("missing.yaml").path

        // Without FFmpeg (or with the wrong path), an audio file fails clearly.
        let wav = directory.appendingPathComponent("take.wav")
        try Data(Array("RIFF".utf8) + [0, 0, 0, 0] + Array("WAVEfmt ".utf8)).write(to: wav)
        let missingTools = await CLI.run(arguments: ["forensiclens-cli", "report", wav.path, "--ffmpeg", "/nonexistent/ffmpeg", "--config", config])
        XCTAssertEqual(missingTools, 1)

        // Audio-only commands and options don't apply to images.
        let image = directory.appendingPathComponent("photo.ppm").path
        try Data(ImageEncoder.encodePPM(Fixtures.noiseBuffer(width: 48, height: 48, seed: 3))).write(to: URL(fileURLWithPath: image))
        let spliceOnImage = await CLI.run(arguments: ["forensiclens-cli", "audiosplice", image, "--config", config])
        XCTAssertEqual(spliceOnImage, 1)
        let durationOnImage = await CLI.run(arguments: ["forensiclens-cli", "report", image, "--max-audio-duration", "10", "--config", config])
        XCTAssertEqual(durationOnImage, 1)

        let tools = try VideoFixtures.tools()
        let ffmpeg = tools.ffmpeg.deletingLastPathComponent().path
        try VideoFixtures.encodeAudio(AudioFixtures.splicedTake(), sampleRate: rate, to: wav, codec: ["-c:a", "pcm_s16le"], tools: tools)
        let mka = directory.appendingPathComponent("take.mka")
        try VideoFixtures.encodeAudio(AudioFixtures.splicedTake(), sampleRate: rate, to: mka, codec: ["-c:a", "pcm_s16le"], tools: tools)

        for arguments in [
            ["report", wav.path],
            ["audiosplice", wav.path, "--json"],
            ["audionoise", wav.path, "--max-audio-duration", "3"],
            ["report", mka.path, "--narrative", "full"],
        ] {
            let exitCode = await CLI.run(arguments: ["forensiclens-cli"] + arguments + ["--config", config, "--ffmpeg", ffmpeg])
            XCTAssertEqual(exitCode, 0, "\(arguments)")
        }
        let imageCheckOnAudio = await CLI.run(arguments: ["forensiclens-cli", "clone", wav.path, "--config", config, "--ffmpeg", ffmpeg])
        XCTAssertEqual(imageCheckOnAudio, 1)
        let html = await CLI.run(arguments: ["forensiclens-cli", "report", wav.path, "--html-report", directory.appendingPathComponent("r.html").path, "--config", config, "--ffmpeg", ffmpeg])
        XCTAssertEqual(html, 1)
    }
}
