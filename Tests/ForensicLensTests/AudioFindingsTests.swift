import XCTest
import ForensicLens
@testable import AudioForensics

/// The audio checks' findings, their calibration, and the narrative about
/// a recording -- on hand-built check results with known answers.
final class AudioFindingsTests: XCTestCase {
    private let splice = AudioDiscontinuity(time: 1.5, sample: 72_000, sharpness: 80, backgroundRatio: 33, levelChange: 9.5, envelopeChange: 17, weight: 85)

    private func spliceResult(_ discontinuities: [AudioDiscontinuity], total: Int? = nil) -> WaveformDiscontinuityResult {
        WaveformDiscontinuityResult(discontinuities: discontinuities, totalFound: total ?? discontinuities.count, typicalEnvelopeChange: 1.5, notAssessedReason: nil)
    }

    private let noisier = NoiseFloorSegment(start: 1.5, end: 2.5, level: -30.5, baseline: -50.5, weight: 70)

    private func noiseResult(_ segments: [NoiseFloorSegment]) -> NoiseFloorResult {
        NoiseFloorResult(levels: [], baseline: -50.5, spread: 0.4, cutoff: 6, segments: segments, notAssessedReason: nil)
    }

    // MARK: - Findings

    func testABreakInTheWaveformIsAFindingAtItsTime() throws {
        let finding = AudioFindings.splice(spliceResult([splice], total: 3))
        XCTAssertEqual(finding.analyzerID, "audiosplice")
        XCTAssertEqual(finding.score, 85, accuracy: 1e-9)
        XCTAssertEqual(DetectorStatus.classify(finding), .flagged)
        XCTAssertEqual(finding.summary, "Found 3 breaks in the waveform, the strongest at 1.5 s.")
        let indicator = try XCTUnwrap(finding.indicators.first)
        XCTAssertEqual(indicator.message, "A break in the waveform at 1.5 s: the signal jumps within a single sample, the level changes by +9.5 dB, and the spectrum changes shape (17.0 dB, against 1.5 dB between neighboring stretches elsewhere).")
        let range = try XCTUnwrap(indicator.timeRanges.first)
        XCTAssertEqual(range.start, 1.48, accuracy: 1e-9)
        XCTAssertEqual(range.end, 1.52, accuracy: 1e-9)
        XCTAssertEqual(finding.indicators.last?.message, "2 weaker breaks are not listed.")
    }

    func testCleanAndUnjudgedTracksSayWhich() {
        XCTAssertEqual(DetectorStatus.classify(AudioFindings.splice(spliceResult([]))), .clean)
        let short = WaveformDiscontinuityResult(discontinuities: [], totalFound: 0, typicalEnvelopeChange: 0, notAssessedReason: "the track is shorter than 1 s")
        XCTAssertEqual(DetectorStatus.classify(AudioFindings.splice(short)), .notAssessed)
        XCTAssertEqual(DetectorStatus.classify(AudioFindings.noise(noiseResult([]))), .clean)
        let silent = NoiseFloorResult(levels: [], baseline: 0, spread: 0, cutoff: 0, segments: [], notAssessedReason: "the track is silent")
        XCTAssertEqual(AudioFindings.noise(silent).summary, "Background-noise consistency not assessed: the track is silent.")
    }

    func testANoisierStretchIsAFindingOverItsDuration() throws {
        let finding = AudioFindings.noise(noiseResult([noisier]))
        XCTAssertEqual(finding.score, 70, accuracy: 1e-9)
        let indicator = try XCTUnwrap(finding.indicators.first)
        XCTAssertEqual(indicator.message, "From 1.5 s to 2.5 s, the background noise is 20.0 dB louder than in the rest of the recording (-30.5 dBFS against -50.5 dBFS).")
        XCTAssertEqual(indicator.timeRanges, [TimeRange(start: 1.5, end: 2.5)])
    }

    func testCodecTracesCombineIntoOneFinding() throws {
        let bandwidth = CodecBandwidthResult(windows: [], baselineCutoff: 16_000,
                                             segments: [CodecBandwidthSegment(start: 2, end: 4, cutoff: 11_000, baselineCutoff: 16_000, weight: 59)], notAssessedReason: nil)
        let bitrate = BitrateConsistencyResult(bitrates: [], baseline: 128_000, variation: 0, isConstantBitrate: true,
                                               segments: [BitrateSegment(start: 2, end: 4, bitrate: 64_000, baseline: 128_000, weight: 55)], notAssessedReason: nil)
        let finding = AudioFindings.codec(CodecAnalysis(codec: "mp3", lossless: false, bandwidth: bandwidth, bitrate: bitrate, transcode: nil))
        XCTAssertEqual(finding.score, 100 * (1 - 0.41 * 0.45), accuracy: 1e-9)
        XCTAssertEqual(finding.summary, "Found 2 signs of re-encoding in the mp3 track.")
        XCTAssertEqual(finding.indicators.map(\.message), [
            "From 2.0 s to 4.0 s, the audio stops at 11.0 kHz, where the rest of the track stops at 16.0 kHz: this stretch went through an encoder at a different quality setting.",
            "From 2.0 s to 4.0 s, the constant-bitrate stream is coded at 64 kbit/s instead of 128 kbit/s: this stretch was encoded separately.",
        ])

        let transcoded = AudioFindings.codec(CodecAnalysis(codec: "flac", lossless: true,
                                                           bandwidth: CodecBandwidthResult(windows: [], baselineCutoff: 11_000, segments: [], notAssessedReason: nil),
                                                           bitrate: nil, transcode: TranscodeFinding(measuredCutoff: 11_000, expectedCutoff: nil, weight: 45)))
        XCTAssertEqual(transcoded.indicators.first?.message, "This flac file is lossless, yet its audio stops sharply at 11.0 kHz: it was encoded with a lossy codec before.")
        XCTAssertTrue(transcoded.indicators.first?.timeRanges.isEmpty ?? false, "it's about the whole track")
    }

    func testACleanOrUnmeasurableCodecFinding() {
        let clean = AudioFindings.codec(CodecAnalysis(codec: "aac", lossless: false,
                                                      bandwidth: CodecBandwidthResult(windows: [], baselineCutoff: 16_000, segments: [], notAssessedReason: nil),
                                                      bitrate: BitrateConsistencyResult(bitrates: [], baseline: 128_000, variation: 0.08, isConstantBitrate: false, segments: [], notAssessedReason: nil),
                                                      transcode: nil))
        XCTAssertEqual(DetectorStatus.classify(clean), .clean)
        XCTAssertEqual(clean.summary, "The track looks encoded in one pass: its bandwidth and bitrate stay the same throughout.")
        XCTAssertEqual(clean.indicators.map(\.message), ["Bandwidth: the audio stops at 16.0 kHz throughout.", "Bitrate: 128 kbit/s, variable throughout."])

        let quiet = AudioFindings.codec(CodecAnalysis(codec: "pcm_s16le", lossless: true,
                                                      bandwidth: CodecBandwidthResult(windows: [], baselineCutoff: nil, segments: [], notAssessedReason: "too quiet"),
                                                      bitrate: nil, transcode: nil))
        XCTAssertEqual(DetectorStatus.classify(quiet), .notAssessed)
    }

    func testScoresCombineAndAreCapped() {
        XCTAssertEqual(AudioFindings.combined([55, 45]), 75.25, accuracy: 1e-9)
        XCTAssertEqual(AudioFindings.combined([85, 85, 85]), 90)
        XCTAssertEqual(AudioFindings.combined([]), 0)
    }

    // MARK: - Calibration and narrative

    func testAgreeingAudioChecksBoostConfidenceAndTheNarrativeSpeaksOfARecording() throws {
        // Waveform 85/90 x 0.5 = 0.4722, noise 70/90 x 0.4 = 0.3111; they
        // overlap at 1.50-1.52 s: boost 0.5 x mean = 0.1958.
        // 1 - 0.5278 x 0.6889 x 0.8042 = 0.7076.
        let findings = [AudioFindings.splice(spliceResult([splice])), AudioFindings.noise(noiseResult([noisier]))]
        let report = ReportExplainer(catalog: AudioDetectors.catalog, subject: .audio).explain(SuspicionScorer().score(findings))
        let confidence = try XCTUnwrap(report.confidence)
        XCTAssertEqual(confidence.score, 70.8, accuracy: 0.05)
        let agreement = try XCTUnwrap(confidence.timelineAgreements.first)
        XCTAssertEqual(Set(agreement.families), [.audioWaveform, .audioNoise])
        XCTAssertTrue(agreement.applied)

        let explanation = try XCTUnwrap(report.explanation)
        XCTAssertTrue(explanation.headline.contains("recording"), explanation.headline)
        XCTAssertTrue(explanation.summary.contains("same part of the recording"), explanation.summary)
        let lead = try XCTUnwrap(explanation.keyFindings.first)
        XCTAssertTrue(lead.text.contains("the recording was flagged by"), lead.text)
        XCTAssertTrue(lead.text.contains("the waveform continuity check") && lead.text.contains("the background-noise check"), lead.text)
    }

    func testTheAudioCatalogKeepsTheBuiltInDetectors() {
        XCTAssertEqual(AudioDetectors.catalog.profile(for: "audiocodec").family, .compressionHistory)
        XCTAssertEqual(AudioDetectors.catalog.profile(for: "prnu").reliability, 0.8)
        XCTAssertEqual(Set(AudioDetectors.profiles.map(\.analyzerID)), Set(AudioFindings.allIDs))
        XCTAssertEqual(Set(AudioDetectors.wordings.map(\.analyzerID)), Set(AudioFindings.allIDs))
    }
}
