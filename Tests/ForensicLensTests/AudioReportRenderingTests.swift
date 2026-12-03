import XCTest
import ForensicLens
import AudioForensics
@testable import VideoForensics

/// The text pieces audio reports are built from, on hand-made analyses:
/// no FFmpeg needed.
final class AudioReportRenderingTests: XCTestCase {
    private let metadata = AudioMetadata(formatName: "mp3", codec: "mp3", sampleRate: 44_100, channels: 2, bitRate: 128_000, duration: 61.5)

    private func analysis(noiseFloor: Double? = -52.3, cutoff: Double? = 16_000, bitrate: Double? = 128_400, truncated: Bool = false,
                          findings: [AnalyzerFinding] = [AnalyzerFinding.clean(analyzerID: "audiocodec", summary: "clean")]) -> AudioTrackAnalysis {
        AudioTrackAnalysis(metadata: metadata, analyzedDuration: 61.5, analysisSampleRate: 44_100, truncated: truncated, decoderMessages: nil,
                           findings: findings, noiseFloor: noiseFloor, bandwidthCutoff: cutoff, measuredBitrate: bitrate)
    }

    func testTheStreamIsDescribedInOneLine() {
        XCTAssertEqual(AudioReportTextRenderer.streamDescription(metadata), "mp3, 44100 Hz, 2 channels, 128 kbit/s, 1:01.5")
        let mono = AudioMetadata(formatName: "wav", codec: "pcm_s16le", sampleRate: 48_000, channels: 1)
        XCTAssertEqual(AudioReportTextRenderer.streamDescription(mono), "pcm_s16le, 48000 Hz, 1 channel")
    }

    func testMeasurementsListOnlyWhatWasMeasured() {
        XCTAssertEqual(AudioReportTextRenderer.measurements(analysis()),
                       ["Audio measurements: background noise floor about -52.3 dBFS; bandwidth up to 16.0 kHz; 128 kbit/s measured from the packets."])
        XCTAssertEqual(AudioReportTextRenderer.measurements(analysis(noiseFloor: nil, cutoff: nil, bitrate: nil)),
                       ["Audio measurements: full bandwidth."])
        XCTAssertEqual(AudioReportTextRenderer.measurements(analysis(noiseFloor: nil, cutoff: nil, bitrate: nil, findings: [])), [],
                       "no codec check, nothing measured")
    }

    func testAVideoReportShowsItsAudioTrackOrWhyItWasSkipped() {
        XCTAssertEqual(VideoReportTextRenderer.audioTrack(analysis(), skipped: nil).first,
                       "Audio track: mp3, 44100 Hz, 2 channels, 128 kbit/s, 1:01.5.")
        XCTAssertEqual(VideoReportTextRenderer.audioTrack(nil, skipped: "Could not decode the video's frames: corrupt"),
                       ["Audio track: skipped, it could not be decoded (Could not decode the video's frames: corrupt)."])
        XCTAssertEqual(VideoReportTextRenderer.audioTrack(nil, skipped: nil), [], "a silent video has no audio section")
        XCTAssertEqual(VideoReportTextRenderer.timeline(VideoTimeline(duration: 61.5, segments: [], samples: []), noun: "recording"),
                       ["Timeline", "--------", "No check flagged any part of the recording (1:01.5 long)."])
    }

    func testATruncatedTrackSaysSo() {
        XCTAssertEqual(AudioReportTextRenderer.decoding(analysis(truncated: true)),
                       ["Analyzed 1:01.5 at 44100 Hz, mixed to mono (only the start of the track: see audio.maximumDuration)"])
    }
}
