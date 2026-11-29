import XCTest
@testable import AudioForensics

/// Background-noise consistency: on per-window floor levels with exact
/// answers, then on a synthetic recording with a stretch from a noisier one.
final class NoiseFloorConsistencyTests: XCTestCase {
    private let rate = AudioFixtures.sampleRate

    // MARK: - On floor levels

    func testARunOfNoisierWindowsIsAStretchFromElsewhere() throws {
        let levels = [Double](repeating: -60, count: 10) + [-40, -40, -40] + [Double](repeating: -60, count: 5)
        let result = NoiseFloorConsistency.analyze(levels: levels)
        XCTAssertEqual(result.baseline, -60)
        XCTAssertEqual(result.cutoff, 6, "no natural variation, so the threshold itself")
        let segment = try XCTUnwrap(result.segments.first)
        XCTAssertEqual(result.segments.count, 1)
        XCTAssertEqual(segment.start, 5, accuracy: 1e-12)
        XCTAssertEqual(segment.end, 6.5, accuracy: 1e-12)
        XCTAssertEqual(segment.difference, 20, accuracy: 1e-12)
        XCTAssertEqual(segment.weight, 70, "30 + 4 x (20 - 6), capped at 70")
    }

    func testAQuieterRunIsReportedToo() throws {
        let levels = [Double](repeating: -45, count: 8) + [-70, -70] + [Double](repeating: -45, count: 4)
        let segment = try XCTUnwrap(NoiseFloorConsistency.analyze(levels: levels).segments.first)
        XCTAssertEqual(segment.difference, -25, accuracy: 1e-12)
        XCTAssertEqual(segment.start, 4, accuracy: 1e-12)
    }

    func testASingleWindowIsNotEnough() {
        let levels = [Double](repeating: -60, count: 10) + [-30] + [Double](repeating: -60, count: 5)
        XCTAssertTrue(NoiseFloorConsistency.analyze(levels: levels).segments.isEmpty, "one noisy half second is often just a stretch without pauses")
    }

    func testANaturallyVaryingFloorWidensTheCutoff() {
        var levels: [Double] = []
        for index in 0..<20 { levels.append(index % 2 == 0 ? -60 : -52) }
        levels += [-40, -40]
        let result = NoiseFloorConsistency.analyze(levels: levels)
        XCTAssertGreaterThan(result.cutoff, 12)
        XCTAssertTrue(result.segments.isEmpty)
    }

    func testWhenMostWindowsDifferThereIsNoBaselineToDifferFrom() {
        // Half the track at one floor, half at another: neither is "the rest".
        let levels = [-60, -60, -60, -60, -30, -30, -30, -30]
        let result = NoiseFloorConsistency.analyze(levels: levels.map(Double.init))
        XCTAssertEqual(result.baseline, -45)
        XCTAssertTrue(result.segments.isEmpty, "\(result.segments)")
    }

    func testShortAndSilentTracksAreNotAssessed() {
        XCTAssertEqual(NoiseFloorConsistency.analyze(levels: [-60, -60, -60]).notAssessedReason, "the track is shorter than 2 s")
        XCTAssertEqual(NoiseFloorConsistency.analyze(levels: [Double](repeating: AudioSignal.silenceLevel, count: 8)).notAssessedReason, "the track is silent")
    }

    // MARK: - On a recording

    /// A tone that sounds for 300 ms of every 500, over steady background
    /// noise -- noisier between 2.0 and 3.0 s.
    private func recordingWithNoisierStretch() -> [Float] {
        let count = rate * 5
        let quiet = AudioFixtures.noise(sigma: 0.003, count: count, seed: 21)
        let loud = AudioFixtures.noise(sigma: 0.03, count: count, seed: 22)
        let tone = AudioFixtures.tone(frequency: 330, amplitude: 0.3, duration: 5)
        return (0..<count).map { index in
            let time = Double(index) / Double(rate)
            let background = (2.0..<3.0).contains(time) ? loud[index] : quiet[index]
            let sounding = time.truncatingRemainder(dividingBy: 0.5) < 0.3
            return background + (sounding ? tone[index] : 0)
        }
    }

    func testTheFloorIsMeasuredBetweenTheSounds() {
        let levels = NoiseFloorConsistency.floorLevels(AudioFixtures.signal(recordingWithNoisierStretch()))
        XCTAssertEqual(levels.count, 10)
        XCTAssertEqual(levels[0], 20 * log10(0.003), accuracy: 1.5, "the noise, not the tone")
        XCTAssertEqual(levels[4], 20 * log10(0.03), accuracy: 1.5)
    }

    func testANoisierStretchOfARecordingIsFound() throws {
        let result = NoiseFloorConsistency.analyze(AudioFixtures.signal(recordingWithNoisierStretch()))
        let segment = try XCTUnwrap(result.segments.first)
        XCTAssertEqual(result.segments.count, 1)
        XCTAssertEqual(segment.start, 2, accuracy: 1e-9)
        XCTAssertEqual(segment.end, 3, accuracy: 1e-9)
        XCTAssertEqual(segment.difference, 20, accuracy: 2)
    }

    func testASteadyRecordingIsConsistent() {
        let steady = AudioFixtures.recording(frequency: 330, amplitude: 0.3, noise: 0.003, duration: 5, seed: 23)
        let result = NoiseFloorConsistency.analyze(AudioFixtures.signal(steady))
        XCTAssertNil(result.notAssessedReason)
        XCTAssertTrue(result.segments.isEmpty)
    }
}
