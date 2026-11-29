import XCTest
@testable import AudioForensics

/// Waveform discontinuity detection on synthetic audio: a hard cut between
/// two recordings must be found, at the right sample; continuous changes,
/// crossfades, and natural attacks must not.
final class WaveformDiscontinuityTests: XCTestCase {
    private let rate = AudioFixtures.sampleRate

    /// 1.5 s of a quiet 440 Hz tone in faint noise, then -- cut in without
    /// a crossfade at sample 72,000 -- 1.5 s of a louder 660 Hz tone in
    /// louder noise: two different recordings joined.
    private func splicedRecording() -> [Float] {
        let first = AudioFixtures.recording(frequency: 440, amplitude: 0.15, noise: 0.002, duration: 1.5, seed: 1)
        let second = AudioFixtures.recording(frequency: 660, amplitude: 0.45, noise: 0.006, duration: 1.5, phase: Double.pi / 2, seed: 2)
        return first + second
    }

    // MARK: - Jumps

    func testAStepInTheWaveformIsOneSharpJump() throws {
        let scan = WaveformJumps.scan(AudioFixtures.signal(splicedRecording()), threshold: 12)
        XCTAssertFalse(scan.saturated)
        let jump = try XCTUnwrap(scan.jumps.first)
        XCTAssertEqual(scan.jumps.count, 1, "\(scan.jumps)")
        XCTAssertTrue((72_000...72_001).contains(jump.sample), "\(jump.sample)")
        XCTAssertGreaterThan(jump.sharpness, 12)
        XCTAssertGreaterThan(jump.backgroundRatio, 12)
    }

    func testNoiseAndTonesHaveNoJumps() {
        let steady = AudioFixtures.recording(frequency: 1000, amplitude: 0.5, noise: 0.003, duration: 3, seed: 3)
        XCTAssertTrue(WaveformJumps.scan(AudioFixtures.signal(steady), threshold: 12).jumps.isEmpty)
        let noise = AudioFixtures.noise(sigma: 0.1, count: rate * 3, seed: 4)
        XCTAssertTrue(WaveformJumps.scan(AudioFixtures.signal(noise), threshold: 12).jumps.isEmpty, "white noise's largest spikes stay well under the threshold")
    }

    func testJumpsCloseTogetherAreOneEvent() {
        let jumps = [WaveformJump(sample: 100, magnitude: 1, backgroundRatio: 20, sharpness: 20),
                     WaveformJump(sample: 101, magnitude: 2, backgroundRatio: 20, sharpness: 20),
                     WaveformJump(sample: 9000, magnitude: 1, backgroundRatio: 20, sharpness: 20)]
        XCTAssertEqual(WaveformJumps.merged(jumps, window: 2400).map(\.sample), [101, 9000])
        XCTAssertEqual(WaveformJumps.median([3, 1, 2]), 2)
        XCTAssertEqual(WaveformJumps.median([4, 1, 2, 3]), 2.5)
        XCTAssertEqual(WaveformJumps.median([]), 0)
    }

    // MARK: - Discontinuities

    func testASpliceIsFoundWithItsLevelAndSpectralChange() throws {
        let result = WaveformDiscontinuityDetector.analyze(AudioFixtures.signal(splicedRecording()))
        XCTAssertNil(result.notAssessedReason)
        let splice = try XCTUnwrap(result.discontinuities.first)
        XCTAssertEqual(result.discontinuities.count, 1)
        XCTAssertEqual(splice.time, 1.5, accuracy: 0.001)
        XCTAssertGreaterThan(splice.levelChange, WaveformDiscontinuityDetector.levelChangeThreshold, "the second recording is louder")
        XCTAssertGreaterThan(splice.envelopeChange, 2 * result.typicalEnvelopeChange)
        XCTAssertGreaterThanOrEqual(splice.weight, 80, "a jump, a level change, and a new spectrum")
    }

    func testAContinuousRecordingHasNoDiscontinuity() {
        // Pitch, loudness, and noise all change -- smoothly.
        let glide = AudioFixtures.glide(from: 440, to: 620, amplitudes: (0.2, 0.5), duration: 4, noise: 0.002, seed: 5)
        let result = WaveformDiscontinuityDetector.analyze(AudioFixtures.signal(glide))
        XCTAssertNil(result.notAssessedReason)
        XCTAssertTrue(result.discontinuities.isEmpty, "\(result.discontinuities)")
    }

    func testACrossfadedJoinLeavesNoStep() {
        let first = AudioFixtures.recording(frequency: 440, amplitude: 0.15, noise: 0.002, duration: 1.5, seed: 1)
        let second = AudioFixtures.recording(frequency: 660, amplitude: 0.45, noise: 0.002, duration: 1.5, phase: Double.pi / 2, seed: 2)
        let joined = AudioFixtures.crossfaded(first, second, overlap: rate / 50)
        XCTAssertTrue(WaveformDiscontinuityDetector.analyze(AudioFixtures.signal(joined)).discontinuities.isEmpty,
                      "a 20 ms crossfade hides the cut from this check (a documented limitation)")
    }

    func testASoundThatBuildsUpIsNotACut() {
        // A bell-like 2 kHz note rising over 10 ms and decaying, on top of a
        // quiet tone: an attack, loud and sudden, but not instantaneous.
        var samples = AudioFixtures.recording(frequency: 300, amplitude: 0.1, noise: 0.002, duration: 3, seed: 6)
        let note = AudioFixtures.tone(frequency: 2000, amplitude: 0.6, duration: 0.5)
        let start = rate
        let attack = rate / 100
        for index in 0..<note.count {
            let envelope = index < attack ? Float(index) / Float(attack) : exp(-Float(index - attack) / Float(rate / 10))
            samples[start + index] += note[index] * envelope
        }
        XCTAssertTrue(WaveformDiscontinuityDetector.analyze(AudioFixtures.signal(samples)).discontinuities.isEmpty)
    }

    func testAClickAloneIsOnlyAWeakSignal() throws {
        var samples = AudioFixtures.recording(frequency: 440, amplitude: 0.3, noise: 0.002, duration: 2, seed: 8)
        samples[rate] += 0.5
        let click = try XCTUnwrap(WaveformDiscontinuityDetector.analyze(AudioFixtures.signal(samples)).discontinuities.first)
        XCTAssertEqual(click.time, 1, accuracy: 0.001)
        XCTAssertLessThan(click.weight, 60, "no change in level or spectrum around it")
    }

    func testTracksThatCantBeJudged() {
        XCTAssertEqual(WaveformDiscontinuityDetector.analyze(AudioFixtures.signal(AudioFixtures.tone(frequency: 440, amplitude: 0.5, duration: 0.5))).notAssessedReason,
                       "the track is shorter than 1 s")
        XCTAssertEqual(WaveformDiscontinuityDetector.analyze(AudioFixtures.signal([Float](repeating: 0, count: rate * 2))).notAssessedReason,
                       "the track is silent")
    }

    func testEnvelopeShapeIgnoresOverallLoudness() throws {
        XCTAssertEqual(try XCTUnwrap(WaveformDiscontinuityDetector.shapeDistance([-20, -30, -40], [-26, -36, -46])), 0, accuracy: 1e-12)
        XCTAssertEqual(try XCTUnwrap(WaveformDiscontinuityDetector.shapeDistance([0, 0], [3, -3])), 3, accuracy: 1e-12)
        XCTAssertNil(WaveformDiscontinuityDetector.shapeDistance([1], [1, 2]))
        XCTAssertEqual(WaveformDiscontinuityDetector.fftSize(forContext: 9600), 2048)
        XCTAssertEqual(WaveformDiscontinuityDetector.fftSize(forContext: 1600), 512)
    }
}
