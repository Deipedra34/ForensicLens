import XCTest
@testable import AudioForensics

/// The codec-level checks that read the stream rather than the waveform:
/// bitrate consistency from packet sizes, and the earlier-encode
/// (transcoding) check from the measured bandwidth.
final class CodecConsistencyTests: XCTestCase {
    /// `seconds` of packets 1/32 s long (an exact binary fraction, so every
    /// window holds exactly 32), sized by `size(window)`.
    private func packets(seconds: Int, timed: Bool = true, size: (Int) -> Int) -> [AudioPacket] {
        (0..<(seconds * 32)).map { index in
            AudioPacket(time: timed ? Double(index) / 32 : nil, duration: 1.0 / 32, size: size(index / 32))
        }
    }

    // MARK: - Bitrate

    func testAStretchAtAnotherBitrateInAConstantBitrateStreamIsFound() throws {
        // 500 bytes x 32 per second = 128 kbit/s, except 4-6 s at 64 kbit/s.
        let stream = packets(seconds: 10) { window in (4..<6).contains(window) ? 250 : 500 }
        let result = BitrateConsistency.analyze(stream)
        XCTAssertEqual(result.bitrates.count, 10)
        XCTAssertEqual(result.baseline, 128_000)
        XCTAssertTrue(result.isConstantBitrate)
        let segment = try XCTUnwrap(result.segments.first)
        XCTAssertEqual(result.segments.count, 1)
        XCTAssertEqual(segment.start, 4)
        XCTAssertEqual(segment.end, 6)
        XCTAssertEqual(segment.bitrate, 64_000)
        XCTAssertEqual(segment.weight, 55)
    }

    func testAVariableBitrateStreamNeedsALargerChange() throws {
        let swing = [1.0, 1.1, 0.9, 1.05, 0.95, 1.08, 0.92, 1.0, 1.1, 0.9, 1.04, 0.96]
        let natural = packets(seconds: 12) { window in Int(500 * swing[window]) }
        let calm = BitrateConsistency.analyze(natural)
        XCTAssertFalse(calm.isConstantBitrate)
        XCTAssertTrue(calm.segments.isEmpty)

        let louder = packets(seconds: 12) { window in Int(500 * swing[window] * ((6..<8).contains(window) ? 1.25 : 1)) }
        XCTAssertTrue(BitrateConsistency.analyze(louder).segments.isEmpty, "a 25% swing is ordinary for variable bitrate")

        let spliced = packets(seconds: 12) { window in Int(500 * swing[window] * ((6..<8).contains(window) ? 0.45 : 1)) }
        let segment = try XCTUnwrap(BitrateConsistency.analyze(spliced).segments.first)
        XCTAssertEqual(segment.start, 6)
        XCTAssertEqual(segment.weight, 35, "weaker evidence than in a constant-bitrate stream")
    }

    func testPacketsWithoutTimesArePlacedByTheirDurations() {
        let stream = packets(seconds: 5, timed: false) { _ in 500 }
        XCTAssertEqual(BitrateConsistency.bitrates(stream), [128_000, 128_000, 128_000, 128_000, 128_000])
    }

    func testShortStreamsAreNotAssessed() {
        XCTAssertEqual(BitrateConsistency.analyze(packets(seconds: 3) { _ in 500 }).notAssessedReason, "the stream is shorter than 4 s")
        XCTAssertEqual(BitrateConsistency.analyze([]).notAssessedReason, "the stream is shorter than 4 s")
    }

    // MARK: - Transcoding

    func testExpectedBandwidthFollowsCodecAndBitrate() {
        XCTAssertEqual(TranscodeCheck.expectedMinimumCutoff(codec: "mp3", bitrate: 256_000, channels: 2, sampleRate: 44_100), 18_000)
        XCTAssertEqual(TranscodeCheck.expectedMinimumCutoff(codec: "mp3", bitrate: 128_000, channels: 2, sampleRate: 44_100), 15_000)
        XCTAssertEqual(TranscodeCheck.expectedMinimumCutoff(codec: "mp3", bitrate: 64_000, channels: 1, sampleRate: 44_100), 15_000, "mono gets the whole bitrate")
        XCTAssertEqual(TranscodeCheck.expectedMinimumCutoff(codec: "aac", bitrate: 128_000, channels: 2, sampleRate: 48_000), 14_000)
        XCTAssertEqual(TranscodeCheck.expectedMinimumCutoff(codec: "aac", bitrate: 96_000, channels: 1, sampleRate: 22_050), 10_025, "capped below half the sample rate")
        XCTAssertNil(TranscodeCheck.expectedMinimumCutoff(codec: "opus", bitrate: 128_000, channels: 2, sampleRate: 48_000))
        XCTAssertNil(TranscodeCheck.expectedMinimumCutoff(codec: "mp3", bitrate: 32_000, channels: 2, sampleRate: 44_100))
    }

    func testAHighBitrateFileWithALowBitrateBandwidthWasReencoded() throws {
        let finding = try XCTUnwrap(TranscodeCheck.check(baselineCutoff: 11_000, codec: "mp3", bitrate: 256_000, channels: 2, sampleRate: 44_100))
        XCTAssertEqual(finding.expectedCutoff, 18_000)
        XCTAssertEqual(finding.measuredCutoff, 11_000)
        XCTAssertEqual(finding.weight, 40)
        XCTAssertNil(TranscodeCheck.check(baselineCutoff: 17_000, codec: "mp3", bitrate: 256_000, channels: 2, sampleRate: 44_100), "within the margin")
        XCTAssertNil(TranscodeCheck.check(baselineCutoff: nil, codec: "mp3", bitrate: 256_000, channels: 2, sampleRate: 44_100), "full band")
        XCTAssertNil(TranscodeCheck.check(baselineCutoff: 11_000, codec: "mp3", bitrate: 0, channels: 2, sampleRate: 44_100), "unknown bitrate")
    }

    func testALosslessFileWithAnEncodersCutoffWasLossyBefore() throws {
        let finding = try XCTUnwrap(TranscodeCheck.check(baselineCutoff: 11_000, codec: "flac", bitrate: 0, channels: 2, sampleRate: 48_000))
        XCTAssertNil(finding.expectedCutoff)
        XCTAssertEqual(finding.weight, 45)
        XCTAssertNotNil(TranscodeCheck.check(baselineCutoff: 15_000, codec: "pcm_s16le", bitrate: 1_536_000, channels: 2, sampleRate: 48_000))
        XCTAssertNil(TranscodeCheck.check(baselineCutoff: 20_500, codec: "pcm_s16le", bitrate: 1_536_000, channels: 2, sampleRate: 48_000),
                     "an analog-to-digital converter's own anti-alias filter")
    }
}
