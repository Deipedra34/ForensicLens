import XCTest
import ForensicLens
import ImageDecoding
@testable import VideoForensics

/// Cross-frame sensor-noise consistency: first on hand-built correlation
/// matrices, then on simulated captures from two different sensors.
final class CrossFramePRNUTests: XCTestCase {
    /// A correlation matrix where frames in the same `group` correlate
    /// `within`, and frames in different groups `across`.
    private func matrix(groups: [Int], within: Double = 0.1, across: Double = 0) -> [[Double?]] {
        groups.indices.map { row in
            groups.indices.map { column in
                row == column ? nil : (groups[row] == groups[column] ? within : across)
            }
        }
    }

    // MARK: - Consistency on correlation matrices

    func testASegmentFromAnotherSensorIsFound() throws {
        let result = CrossFramePRNUConsistency.analyze(correlations: matrix(groups: [0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1]))
        let segment = try XCTUnwrap(result.segment)
        XCTAssertEqual(segment.firstSample, 8)
        XCTAssertEqual(segment.lastSample, 11)
        XCTAssertEqual(segment.restCorrelation, 0.1, accuracy: 1e-12)
        XCTAssertEqual(segment.crossCorrelation, 0, accuracy: 1e-12)
        XCTAssertEqual(try XCTUnwrap(segment.segmentCorrelation), 0.1, accuracy: 1e-12, "the spliced frames agree with each other")
        XCTAssertEqual(segment.score, 100, accuracy: 1e-9)
        XCTAssertNil(result.notAssessedReason)
    }

    func testASegmentInTheMiddleIsFoundExactly() throws {
        let result = CrossFramePRNUConsistency.analyze(correlations: matrix(groups: [0, 0, 0, 0, 1, 1, 1, 0, 0, 0, 0, 0], across: 0.02))
        let segment = try XCTUnwrap(result.segment)
        XCTAssertEqual(segment.firstSample, 4)
        XCTAssertEqual(segment.lastSample, 6)
        XCTAssertEqual(segment.score, 90, accuracy: 1e-9, "50 + 50 x (1 - 0.02 / 0.1)")
    }

    func testConsistentFramesAreClean() {
        let result = CrossFramePRNUConsistency.analyze(correlations: matrix(groups: Array(repeating: 0, count: 10), within: 0.08))
        XCTAssertNil(result.segment)
        XCTAssertNil(result.notAssessedReason)
        XCTAssertEqual(try XCTUnwrap(result.meanCorrelation), 0.08, accuracy: 1e-12)
    }

    func testAPartialDropIsNotEnough() {
        // The run correlates 0.06 with the rest: more than half of 0.1.
        XCTAssertNil(CrossFramePRNUConsistency.analyze(correlations: matrix(groups: [0, 0, 0, 0, 0, 0, 1, 1, 1], across: 0.06)).segment)
        XCTAssertNotNil(CrossFramePRNUConsistency.analyze(correlations: matrix(groups: [0, 0, 0, 0, 0, 0, 1, 1, 1], across: 0.04)).segment)
    }

    func testASingleOddFrameIsNotASegment() {
        // One dark or blurred frame correlating with nothing.
        XCTAssertNil(CrossFramePRNUConsistency.analyze(correlations: matrix(groups: [0, 0, 0, 0, 0, 1, 0, 0, 0, 0], across: 0.02)).segment)
    }

    func testWeakNoiseOrTooFewFramesAreNotAssessed() {
        let weak = CrossFramePRNUConsistency.analyze(correlations: matrix(groups: Array(repeating: 0, count: 8), within: 0.001))
        XCTAssertEqual(weak.notAssessedReason, "the sensor noise is too weak to compare between frames (mean correlation 0.001)")
        let few = CrossFramePRNUConsistency.analyze(correlations: matrix(groups: [0, 0, 1]))
        XCTAssertEqual(few.notAssessedReason, "fewer than 4 frames had measurable sensor noise")
        XCTAssertEqual(CrossFramePRNUConsistency.analyze(correlations: []).frameCount, 0)
    }

    func testMissingPairsAreSkipped() throws {
        var correlations = matrix(groups: [0, 0, 0, 0, 0, 0, 1, 1, 1])
        correlations[0][1] = nil
        correlations[1][0] = nil
        correlations[2][7] = .nan
        XCTAssertEqual(try XCTUnwrap(CrossFramePRNUConsistency.analyze(correlations: correlations).segment).firstSample, 6)
    }

    // MARK: - Residuals of simulated captures

    private func frames(sensors: [UInt64], size: Int = 256) throws -> [DecodedFrame] {
        let patterns = Dictionary(uniqueKeysWithValues: Set(sensors).map { ($0, Fixtures.sensorPattern(width: size, height: size, seed: $0)) })
        return try sensors.enumerated().map { index, sensor in
            let pixels = try Fixtures.simulatedCapture(width: size, height: size, sensor: patterns[sensor] ?? [], sceneSeed: index + 1, noiseSeed: 500 + UInt64(index))
            return DecodedFrame(sample: index, frameNumber: index, time: Double(index) / 3, pixels: pixels)
        }
    }

    func testFramesFromASecondCameraAreFlaggedWithTheirTimes() throws {
        var collector = CrossFramePRNUCollector(plannedSamples: 9)
        for frame in try frames(sensors: [7, 7, 7, 7, 7, 7, 8, 8, 8]) {
            collector.add(frame)
        }
        XCTAssertEqual(collector.samples, Array(0..<9))
        let result = collector.result()
        let segment = try XCTUnwrap(result.segment, "mean correlation \(String(describing: result.meanCorrelation))")
        XCTAssertEqual(segment.firstSample, 6)
        XCTAssertEqual(segment.lastSample, 8)
        XCTAssertGreaterThan(segment.restCorrelation, CrossFramePRNUConsistency.minimumRestCorrelation)

        let plan = FrameSamplingPlan(times: (0..<9).map { Double($0) / 3 }, everyFrames: 1, everySeconds: 2, maximumFrames: 100)
        let finding = CrossFramePRNUFinding.finding(from: result, samples: collector.samples, plan: plan)
        XCTAssertEqual(finding.analyzerID, "prnutemporal")
        XCTAssertEqual(DetectorStatus.classify(finding), .flagged)
        let range = try XCTUnwrap(finding.indicators.first?.timeRanges.first)
        XCTAssertEqual(range.start, 2, accuracy: 1e-9)
        XCTAssertEqual(range.end, 3, accuracy: 1e-9)
        XCTAssertEqual(range.firstFrame, 6)
        XCTAssertEqual(range.lastFrame, 8)
        XCTAssertTrue(finding.summary.hasPrefix("Part of the video from 2.0 s to 3.0 s (frames 6-8) has different sensor noise"), finding.summary)
    }

    func testFramesFromOneCameraAreConsistent() throws {
        var collector = CrossFramePRNUCollector(plannedSamples: 8)
        for frame in try frames(sensors: Array(repeating: 7, count: 8)) {
            collector.add(frame)
        }
        let finding = CrossFramePRNUFinding.finding(from: collector.result(), samples: collector.samples,
                                                    plan: FrameSamplingPlan(times: (0..<8).map(Double.init), everyFrames: 1, everySeconds: 1, maximumFrames: 100))
        XCTAssertEqual(DetectorStatus.classify(finding), .clean, finding.summary)
        XCTAssertTrue(finding.summary.hasPrefix("The sensor noise is consistent across the 8 compared frames"), finding.summary)
    }

    func testFlatFramesAreLeftOutAndManyFramesAreThinned() throws {
        var collector = CrossFramePRNUCollector(plannedSamples: 4)
        let flat = try PixelBuffer(width: 64, height: 64, channels: 3, pixels: [UInt8](repeating: 128, count: 64 * 64 * 3))
        collector.add(DecodedFrame(sample: 0, frameNumber: 0, time: 0, pixels: flat))
        XCTAssertEqual(collector.skippedSamples, [0])
        XCTAssertTrue(collector.samples.isEmpty)
        XCTAssertEqual(CrossFramePRNUFinding.finding(from: collector.result(), samples: collector.samples, plan: FrameSamplingPlan(times: [0], everyFrames: 1, everySeconds: 1, maximumFrames: 1)).summary,
                       "Cross-frame sensor-noise consistency not assessed: fewer than 4 frames had measurable sensor noise.")

        XCTAssertEqual(CrossFramePRNUCollector(plannedSamples: 1000).stride, 9, "at most 120 frames are compared")
        XCTAssertEqual(CrossFramePRNUCollector(plannedSamples: 120).stride, 1)
    }

    func testFramesAreCroppedAroundTheirCenter() throws {
        let width = 1000, height = 600
        let pixels = (0..<(width * height)).map { UInt8(truncatingIfNeeded: ($0 % width) + ($0 / width)) }
        let crop = CrossFramePRNUCollector.centerCrop(try PixelBuffer(width: width, height: height, channels: 1, pixels: pixels), size: 512)
        XCTAssertEqual(crop.width, 512)
        XCTAssertEqual(crop.height, 512)
        XCTAssertEqual(crop.pixels[0], UInt8(truncatingIfNeeded: 244 + 44), "starts at (244, 44)")
        let small = try PixelBuffer(width: 64, height: 32, channels: 1, pixels: [UInt8](repeating: 9, count: 64 * 32))
        XCTAssertEqual(CrossFramePRNUCollector.centerCrop(small, size: 512), small)
    }
}
