import XCTest
import ForensicLens
import AudioForensics
@testable import VideoForensics

/// The `audio:` config section, and reading and decoding audio streams --
/// all without running FFmpeg.
final class AudioConfigTests: XCTestCase {
    // MARK: - Config

    func testDefaults() {
        let config = AudioConfig.default
        XCTAssertTrue(config.enabled)
        XCTAssertTrue(config.waveformDiscontinuity && config.noiseFloorConsistency && config.codecAnalysis)
        XCTAssertEqual(config.discontinuityThreshold, 12)
        XCTAssertEqual(config.noiseFloorThreshold, 6)
        XCTAssertEqual(config.bandwidthTolerance, 1500)
        XCTAssertEqual(config.maximumDuration, 600)
        XCTAssertTrue(config.anyCheckEnabled)
        XCTAssertNoThrow(try config.validate())
    }

    func testAFullSectionParsesThroughTheConfigFile() throws {
        let yaml = """
        video:
          maximumFrames: 20
        audio:
          enabled: yes
          waveformDiscontinuity: false
          discontinuityThreshold: 20
          noiseFloorConsistency: true
          noiseFloorThreshold: 9.5
          codecAnalysis: no
          bandwidthTolerance: 2000
          maximumDuration: 0
        """
        let config = try ConfigLoader.parse(yaml)
        XCTAssertEqual(try AudioConfig.from(config), AudioConfig(enabled: true, waveformDiscontinuity: false, discontinuityThreshold: 20, noiseFloorConsistency: true,
                                                                 noiseFloorThreshold: 9.5, codecAnalysis: false, bandwidthTolerance: 2000, maximumDuration: 0))
        XCTAssertEqual(try VideoConfig.from(config).maximumFrames, 20, "the sections don't interfere")
        XCTAssertFalse(try AudioConfig.parse(["enabled": "false"]).anyCheckEnabled)
        XCTAssertFalse(try AudioConfig.parse(["waveformDiscontinuity": "no", "noiseFloorConsistency": "no", "codecAnalysis": "no"]).anyCheckEnabled)
    }

    func testInvalidValuesAreRejectedWithTheKeyNamed() {
        let cases: [([String: String], String)] = [
            (["discontinuityThreshold": "2"], "audio.discontinuityThreshold must be at least 4"),
            (["noiseFloorThreshold": "0.5"], "audio.noiseFloorThreshold must be at least 1 dB"),
            (["bandwidthTolerance": "100"], "audio.bandwidthTolerance must be at least 250 Hz"),
            (["maximumDuration": "0.5"], "audio.maximumDuration must be 0"),
            (["maximumDuration": "long"], "audio.maximumDuration must be a number"),
            (["codecAnalysis": "maybe"], "audio.codecAnalysis must be true or false"),
            (["spectrogram": "true"], "unknown key \"spectrogram\" under \"audio\""),
        ]
        for (settings, expected) in cases {
            XCTAssertThrowsError(try AudioConfig.parse(settings), "\(settings)") { error in
                guard case .invalidConfig(let message)? = error as? VideoForensicsError else { return XCTFail("\(error)") }
                XCTAssertTrue(message.contains(expected), "\(message) should contain \(expected)")
            }
        }
    }

    func testTheShippedConfigFileDocumentsTheAudioDefaults() throws {
        let path = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("forensiclens.yaml").path
        let config = try ConfigLoader.load(contentsOfFile: path)
        XCTAssertEqual(try AudioConfig.from(config), .default)
        XCTAssertEqual(try VideoConfig.from(config), .default)
        XCTAssertTrue(ConfigLoader.moduleSections.contains("audio"))
    }

    // MARK: - Metadata

    func testTheFirstAudioStreamIsRead() throws {
        let json = #"""
        {"streams": [
            {"index": 0, "codec_type": "video", "codec_name": "h264", "width": 1280, "height": 720},
            {"index": 1, "codec_type": "audio", "codec_name": "aac", "codec_long_name": "AAC (Advanced Audio Coding)", "sample_rate": "48000",
             "channels": 2, "channel_layout": "stereo", "bit_rate": "128000", "duration": "12.000000", "tags": {"handler_name": "SoundHandler"}}
        ], "format": {"format_name": "mov,mp4,m4a,3gp,3g2,mj2", "bit_rate": "2500000", "tags": {"encoder": "Lavf60.16.100"}}}
        """#
        let metadata = try XCTUnwrap(VideoProbe.parseAudioMetadata(json: Data(json.utf8), file: "clip.mp4"))
        XCTAssertEqual(metadata, AudioMetadata(formatName: "mov,mp4,m4a,3gp,3g2,mj2", streamIndex: 1, codec: "aac", codecLongName: "AAC (Advanced Audio Coding)",
                                               sampleRate: 48_000, channels: 2, channelLayout: "stereo", bitRate: 128_000, duration: 12, encoderTag: "Lavf60.16.100"))
        XCTAssertFalse(metadata.isLossless)
    }

    func testAnAudioOnlyFileFallsBackToTheContainersBitrate() throws {
        let json = #"{"streams": [{"index": 0, "codec_type": "audio", "codec_name": "pcm_s16le", "sample_rate": "44100", "channels": 1}], "format": {"format_name": "wav", "bit_rate": "705600", "duration": "3.0"}}"#
        let metadata = try XCTUnwrap(VideoProbe.parseAudioMetadata(json: Data(json.utf8), file: "take.wav"))
        XCTAssertEqual(metadata.bitRate, 705_600)
        XCTAssertEqual(metadata.duration, 3)
        XCTAssertTrue(metadata.isLossless)
    }

    func testMissingOrUnusableAudioStreams() {
        XCTAssertNil(try VideoProbe.parseAudioMetadata(json: Data(#"{"streams": [{"codec_type": "video"}], "format": {}}"#.utf8), file: "silent.mp4"))
        XCTAssertThrowsError(try VideoProbe.parseAudioMetadata(json: Data(#"{"streams": [{"codec_type": "audio", "sample_rate": "0"}]}"#.utf8), file: "x.wav")) { error in
            XCTAssertEqual(error as? VideoForensicsError, .unsupportedAudio("x.wav: the audio stream has no sample rate"))
        }
        XCTAssertThrowsError(try VideoProbe.parseAudioMetadata(json: Data("garbage".utf8), file: "x.wav")) { error in
            guard case .probeFailed? = error as? VideoForensicsError else { return XCTFail("\(error)") }
        }
    }

    // MARK: - Decoding

    func testFfmpegIsAskedForMonoFloatPCM() {
        XCTAssertEqual(AudioExtractor.arguments(input: "file:/a.mp3", streamIndex: 0, sampleRate: 44_100, maximumDuration: 600),
                       ["-v", "error", "-nostdin", "-i", "file:/a.mp3", "-map", "0:0", "-vn", "-sn", "-dn", "-ac", "1", "-ar", "44100",
                        "-t", "600.0", "-acodec", "pcm_f32le", "-f", "f32le", "pipe:1"])
        XCTAssertFalse(AudioExtractor.arguments(input: "file:/a.mp3", streamIndex: 1, sampleRate: 48_000, maximumDuration: 0).contains("-t"), "0 decodes everything")
        XCTAssertEqual(AudioExtractor.analysisRate(for: 96_000), 48_000)
        XCTAssertEqual(AudioExtractor.analysisRate(for: 22_050), 22_050)
    }

    func testDecodedSamplesAreReadSafely() {
        var data = Data()
        for value: Float in [0.5, .nan, 2.0, -0.25] {
            withUnsafeBytes(of: value.bitPattern.littleEndian) { data.append(contentsOf: $0) }
        }
        data.append(contentsOf: [0x01, 0x02])
        XCTAssertEqual(AudioExtractor.samples(fromFloat32LittleEndian: data), [0.5, 0, 1, -0.25],
                       "garbage becomes silence, overshoot is clamped, a partial sample is dropped")
        XCTAssertTrue(AudioExtractor.samples(fromFloat32LittleEndian: Data([1, 2, 3])).isEmpty)
    }
}
