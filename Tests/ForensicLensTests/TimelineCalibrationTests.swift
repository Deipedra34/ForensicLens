import XCTest
@testable import ForensicLens

/// Confidence calibration along the time axis of a video: independent
/// detectors flagging the same stretch earn the same kind of boost as
/// detectors flagging the same area of an image, with hand-worked scores.
final class TimelineCalibrationTests: XCTestCase {
    private func flagged(_ id: String, _ score: Double, _ ranges: [TimeRange] = [], regions: [Region] = []) -> AnalyzerFinding {
        AnalyzerFinding(analyzerID: id, score: score, summary: "\(id) flagged something.",
                        indicators: [Indicator(message: "\(id) indicator", weight: score, regions: regions, timeRanges: ranges)])
    }

    /// The built-in catalog plus two video-style checks.
    private let videoCatalog = DetectorCatalog.builtIn.adding(
        profiles: [
            DetectorProfile(analyzerID: "gop", family: .encodingStructure, scoreCeiling: 100, localizes: false, reliability: 0.5, reliabilityNote: "test"),
            DetectorProfile(analyzerID: "prnutemporal", family: .sensorNoise, scoreCeiling: 100, localizes: false, reliability: 0.6, reliabilityNote: "test"),
        ],
        wordings: []
    )

    private let segment = TimeRange(start: 12, end: 18, firstFrame: 360, lastFrame: 539)

    func testIndependentDetectorsAgreeingOnOneStretchBoostConfidence() throws {
        // CFA 0.6 x 0.7 = 0.42, clone 0.6 x 0.95 = 0.57: without agreement
        // 1 - 0.58 x 0.43 = 0.7506. Two families, mean evidence 0.495, boost
        // 0.2475: 1 - 0.2494 x 0.7525 = 0.8123.
        let calibrator = ConfidenceCalibrator()
        let agreeing = calibrator.calibrate([flagged("cfa", 60, [segment]), flagged("clone", 60, [TimeRange(start: 13, end: 17)])])
        XCTAssertEqual(agreeing.score, 81.2, accuracy: 0.05)
        let agreement = try XCTUnwrap(agreeing.timelineAgreements.first)
        XCTAssertEqual(agreement.analyzerIDs, ["cfa", "clone"])
        XCTAssertEqual(agreement.families, [.demosaicing, .duplication])
        XCTAssertEqual(agreement.boost, 0.2475, accuracy: 1e-9)
        XCTAssertTrue(agreement.applied)
        XCTAssertEqual(agreement.timeRange.start, 13, accuracy: 1e-9)
        XCTAssertEqual(agreement.timeRange.end, 17, accuracy: 1e-9)
        XCTAssertTrue(agreeing.agreements.isEmpty, "no spatial regions involved")

        let apart = calibrator.calibrate([flagged("cfa", 60, [segment]), flagged("clone", 60, [TimeRange(start: 0, end: 2)])])
        XCTAssertEqual(apart.score, 75.1, accuracy: 0.05)
        XCTAssertTrue(apart.timelineAgreements.isEmpty)
    }

    func testVideoChecksFromACatalogAgreeWithEachOther() throws {
        // GOP anomaly at 12.0-12.1 s (0.8 x 0.5 = 0.4) inside the cross-frame
        // PRNU segment (0.7 x 0.6 = 0.42): mean 0.41, boost 0.205;
        // 1 - 0.6 x 0.58 = 0.652, then 1 - 0.348 x 0.795 = 0.7233.
        let confidence = ConfidenceCalibrator(catalog: videoCatalog).calibrate([
            flagged("gop", 80, [TimeRange(start: 12, end: 12.1)]),
            flagged("prnutemporal", 70, [segment]),
        ])
        XCTAssertEqual(confidence.score, 72.3, accuracy: 0.05)
        XCTAssertEqual(confidence.timelineAgreements.first?.families, [.encodingStructure, .sensorNoise])
    }

    func testDetectorsReadingTheSameTraceDoNotCountAsIndependent() {
        // Per-frame PRNU and the cross-frame PRNU check both read sensor noise.
        let confidence = ConfidenceCalibrator(catalog: videoCatalog).calibrate([
            flagged("prnu", 60, [segment]),
            flagged("prnutemporal", 70, [segment]),
        ])
        XCTAssertTrue(confidence.timelineAgreements.isEmpty)
    }

    func testStretchesMustOverlapByAQuarterOfTheShorterOne() {
        let long = TimeRange(start: 0, end: 10)
        XCTAssertFalse(TimelineClustering.overlaps(long, TimeRange(start: 9.8, end: 10.8)), "0.2 s of a 1 s range")
        XCTAssertTrue(TimelineClustering.overlaps(long, TimeRange(start: 9.7, end: 10.7)), "0.3 s of a 1 s range")
        XCTAssertFalse(TimelineClustering.overlaps(long, TimeRange(start: 10, end: 11)), "touching isn't overlapping")
        XCTAssertFalse(TimelineClustering.overlaps(long, TimeRange(start: 5, end: 5)), "an empty range overlaps nothing")
    }

    func testOnlyTheStrongestAgreementOfEitherKindIsApplied() {
        let block = Region(x: 0, y: 0, width: 64, height: 64)
        // Spatial: PRNU + CFA on one block (boost 0.225). Temporal: clone +
        // CFA on one stretch (boost 0.5 x mean(0.855, 0.42) = 0.31875).
        let confidence = ConfidenceCalibrator().calibrate([
            flagged("prnu", 60, regions: [block]),
            AnalyzerFinding(analyzerID: "cfa", score: 60, summary: "flagged", indicators: [Indicator(message: "c", weight: 60, regions: [block], timeRanges: [segment])]),
            flagged("clone", 90, [segment]),
        ])
        let applied = confidence.agreements.filter(\.applied).count + confidence.timelineAgreements.filter(\.applied).count
        XCTAssertEqual(applied, 1)
        XCTAssertEqual(confidence.timelineAgreements.first?.applied, true, "the temporal agreement is stronger here")
        XCTAssertEqual(confidence.agreements.first?.applied, false)
    }

    func testStillImageFindingsHaveNoTimelineAgreements() {
        let block = Region(x: 0, y: 0, width: 64, height: 64)
        let confidence = ConfidenceCalibrator().calibrate([flagged("prnu", 60, regions: [block]), flagged("cfa", 60, regions: [block])])
        XCTAssertTrue(confidence.timelineAgreements.isEmpty)
        XCTAssertEqual(confidence.score, 76.6, accuracy: 0.05, "the v3.0.0 example is unchanged")
    }

    // MARK: - JSON

    func testTimeRangesRoundTripAndOlderJSONStillDecodes() throws {
        let indicator = Indicator(message: "m", weight: 10, timeRanges: [segment])
        XCTAssertEqual(try JSONDecoder().decode(Indicator.self, from: JSONEncoder().encode(indicator)), indicator)
        let plain = try JSONSerialization.jsonObject(with: JSONEncoder().encode(Indicator(message: "m", weight: 10))) as? [String: Any]
        XCTAssertNil(plain?["timeRanges"], "omitted when empty")

        let confidence = ConfidenceCalibrator().calibrate([flagged("cfa", 60, [segment]), flagged("clone", 60, [segment])])
        XCTAssertEqual(try JSONDecoder().decode(CalibratedConfidence.self, from: JSONEncoder().encode(confidence)), confidence)

        // A calibrated confidence from v3.0.0, before timelineAgreements existed.
        let legacy = #"{"score": 40, "verdict": "minor anomalies", "assessedDetectors": 1, "totalDetectors": 1, "contributions": [], "agreements": []}"#
        let decoded = try JSONDecoder().decode(CalibratedConfidence.self, from: Data(legacy.utf8))
        XCTAssertTrue(decoded.timelineAgreements.isEmpty)
        XCTAssertEqual(decoded.score, 40)

        let legacyFinding = #"{"text": "t", "analyzerIDs": ["clone"], "regions": []}"#
        XCTAssertTrue(try JSONDecoder().decode(ReportExplanation.KeyFinding.self, from: Data(legacyFinding.utf8)).timeRanges.isEmpty)
    }

    func testTimeRangeArithmetic() {
        XCTAssertEqual(segment.duration, 6, accuracy: 1e-9)
        XCTAssertEqual(segment.intersection(TimeRange(start: 17, end: 20)), TimeRange(start: 17, end: 18))
        XCTAssertNil(segment.intersection(TimeRange(start: 18, end: 20)))
        XCTAssertEqual(segment.intersection(TimeRange(start: 17, end: 20, firstFrame: 510, lastFrame: 599)), TimeRange(start: 17, end: 18, firstFrame: 510, lastFrame: 539),
                       "the frames both ranges cover")
        let span = TimeRange.spanning([TimeRange(start: 2, end: 3, firstFrame: 60, lastFrame: 89), segment])
        XCTAssertEqual(span, TimeRange(start: 2, end: 18, firstFrame: 60, lastFrame: 539))
        XCTAssertEqual(TimeRange(start: 5, end: 3).end, 5, "an end before the start is clamped")
        XCTAssertEqual(TimeRange(start: -1, end: .nan).start, 0)
    }
}
