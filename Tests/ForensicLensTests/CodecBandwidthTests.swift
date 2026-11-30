import XCTest
@testable import AudioForensics

/// The bandwidth check on synthetic audio: noise low-passed the way a lossy
/// encoder does it, with a stretch "encoded" at another bandwidth.
final class CodecBandwidthTests: XCTestCase {
    private let rate = AudioFixtures.sampleRate

    private func noise(seconds: Double, seed: UInt64) -> [Float] {
        AudioFixtures.noise(sigma: 0.1, count: Int(seconds * Double(rate)), seed: seed)
    }

    private func measure(_ samples: [Float]) throws -> (assessable: Bool, cutoff: Double?) {
        let signal = AudioFixtures.signal(samples)
        let power = try XCTUnwrap(Spectrum.averagePower(signal, range: 0..<samples.count, size: CodecBandwidthAnalysis.fftSize))
        return CodecBandwidthAnalysis.cutoff(power: power, sampleRate: rate)
    }

    // MARK: - One spectrum

    func testAnEncodersCutoffIsFound() throws {
        for cutoff in [16_000.0, 11_000.0, 7_000.0] {
            let measured = try measure(AudioFixtures.lowpassed(noise(seconds: 1, seed: 31), cutoff: cutoff))
            XCTAssertTrue(measured.assessable)
            XCTAssertEqual(try XCTUnwrap(measured.cutoff), cutoff, accuracy: 500, "\(cutoff)")
        }
    }

    func testAFullBandSignalHasNoCutoff() throws {
        let measured = try measure(noise(seconds: 1, seed: 32))
        XCTAssertTrue(measured.assessable)
        XCTAssertNil(measured.cutoff)
    }

    func testANaturalRolloffIsNotAnEdge() throws {
        // Noise through a gentle one-pole low-pass: high frequencies fade,
        // about 6 dB per octave, but there's no edge anywhere.
        var smoothed: [Float] = []
        var previous: Float = 0
        for sample in noise(seconds: 1, seed: 33) {
            previous = 0.75 * previous + 0.25 * sample
            smoothed.append(previous)
        }
        XCTAssertNil(try measure(smoothed).cutoff)
    }

    func testSilenceIsNotAssessable() throws {
        XCTAssertFalse(try measure([Float](repeating: 0, count: rate)).assessable)
    }

    // MARK: - A whole track

    func testAStretchEncodedAtALowerBitrateIsFound() throws {
        // 0-2 s and 4-6 s cut at 16 kHz (128 kbit/s MP3-like), 2-4 s at 11 kHz.
        let source = noise(seconds: 6, seed: 34)
        let outer = AudioFixtures.lowpassed(source, cutoff: 16_000)
        let inner = AudioFixtures.lowpassed(source, cutoff: 11_000)
        let track = Array(outer[0..<(2 * rate)]) + Array(inner[(2 * rate)..<(4 * rate)]) + Array(outer[(4 * rate)...])

        let result = CodecBandwidthAnalysis.analyze(AudioFixtures.signal(track))
        XCTAssertNil(result.notAssessedReason)
        XCTAssertEqual(try XCTUnwrap(result.baselineCutoff), 16_000, accuracy: 500)
        let segment = try XCTUnwrap(result.segments.first)
        XCTAssertEqual(result.segments.count, 1)
        XCTAssertEqual(segment.start, 2, accuracy: 1e-9)
        XCTAssertEqual(segment.end, 4, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(segment.cutoff), 11_000, accuracy: 500)
        XCTAssertGreaterThan(segment.weight, 45)
    }

    func testALossyStretchInALosslessRecordingIsFound() throws {
        let source = noise(seconds: 6, seed: 35)
        let lossy = AudioFixtures.lowpassed(source, cutoff: 16_000)
        let track = Array(source[0..<(2 * rate)]) + Array(lossy[(2 * rate)..<(4 * rate)]) + Array(source[(4 * rate)...])

        let result = CodecBandwidthAnalysis.analyze(AudioFixtures.signal(track))
        XCTAssertNil(result.baselineCutoff, "the recording itself is full band")
        let segment = try XCTUnwrap(result.segments.first)
        XCTAssertEqual(segment.start, 2, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(segment.cutoff), 16_000, accuracy: 500)
    }

    func testAConsistentlyEncodedTrackIsClean() {
        let track = AudioFixtures.lowpassed(noise(seconds: 5, seed: 36), cutoff: 16_000)
        let result = CodecBandwidthAnalysis.analyze(AudioFixtures.signal(track))
        XCTAssertNil(result.notAssessedReason)
        XCTAssertTrue(result.segments.isEmpty)
    }

    // MARK: - On window measurements

    private func window(_ index: Int, _ cutoff: Double?, assessable: Bool = true) -> BandwidthWindow {
        BandwidthWindow(start: Double(index), end: Double(index + 1), assessable: assessable, cutoff: cutoff)
    }

    func testQuietWindowsNeitherBreakNorExtendARun() throws {
        let windows = [window(0, 16_000), window(1, 16_000), window(2, 11_000), window(3, nil, assessable: false), window(4, 11_000),
                       window(5, 16_000), window(6, 16_000), window(7, 16_000)]
        let segment = try XCTUnwrap(CodecBandwidthAnalysis.analyze(windows: windows, nyquist: 24_000).segments.first)
        XCTAssertEqual(segment.start, 2)
        XCTAssertEqual(segment.end, 5)
    }

    func testTooLittleSoundOrNoMajorityIsNoFinding() {
        let quiet = [window(0, 16_000), window(1, nil, assessable: false), window(2, 16_000)]
        XCTAssertEqual(CodecBandwidthAnalysis.analyze(windows: quiet, nyquist: 24_000).notAssessedReason,
                       "fewer than 3 seconds of the track had enough sound to measure its bandwidth")
        let split = [window(0, 16_000), window(1, 16_000), window(2, 11_000), window(3, 11_000)]
        XCTAssertTrue(CodecBandwidthAnalysis.analyze(windows: split, nyquist: 24_000).segments.isEmpty)
    }
}
