import XCTest
import ForensicLens
@testable import VideoForensics

/// Folding per-frame findings into video findings, the merged timeline, and
/// the calibrated confidence and narrative on top -- on synthetic frames,
/// without decoding anything.
final class TimelineAggregationTests: XCTestCase {
    /// Twelve seconds at 30 fps, one frame sampled per second.
    private let plan = FrameSamplingPlan(times: (0..<360).map { Double($0) / 30 }, everyFrames: 0, everySeconds: 1, maximumFrames: 12)

    /// One frame per sample, with a finding per check from `scores`
    /// (sample -> score; absent samples are clean).
    private func frames(_ checks: [String: (scores: [Int: Double], otherwise: String)]) -> [FrameAnalysis] {
        plan.frameNumbers.indices.map { sample in
            let findings = checks.keys.sorted().map { id -> AnalyzerFinding in
                guard let check = checks[id] else { return .clean(analyzerID: id, summary: "") }
                if let score = check.scores[sample] {
                    return AnalyzerFinding(analyzerID: id, score: score, summary: "\(id) found something in sample \(sample).",
                                           indicators: [Indicator(message: "detail", weight: score, regions: [Region(x: 0, y: 0, width: 8, height: 8)])])
                }
                return .clean(analyzerID: id, summary: check.otherwise)
            }
            return FrameAnalysis(sample: sample, frameNumber: plan.frameNumbers[sample], time: plan.frameTimes[sample], overallScore: 0, findings: findings)
        }
    }

    func testAFlaggedStretchBecomesOneIndicatorWithItsTimes() throws {
        let analyzed = frames(["cfa": ([4: 60, 5: 70, 6: 65], "No demosaicing inconsistency detected.")])
        let finding = try XCTUnwrap(TimelineAggregator.aggregate(analyzerID: "cfa", frames: analyzed, plan: plan))
        XCTAssertEqual(finding.score, 70, "the strongest frame")
        XCTAssertEqual(DetectorStatus.classify(finding), .flagged)
        XCTAssertEqual(finding.summary, "Flagged 3 of 12 sampled frames, from 4.0 s to 7.0 s (frames 120-209); strongest at frame 150 (5.0 s).")

        let indicator = try XCTUnwrap(finding.indicators.first)
        XCTAssertEqual(finding.indicators.count, 1)
        XCTAssertEqual(indicator.timeRanges, [TimeRange(start: 4, end: 7, firstFrame: 120, lastFrame: 209)])
        XCTAssertEqual(indicator.weight, 70)
        XCTAssertTrue(indicator.message.hasPrefix("3 sampled frames from 4.0 s to 7.0 s (frames 120-209): cfa found something in sample 5."), indicator.message)
        XCTAssertTrue(indicator.regions.isEmpty, "a frame's regions don't locate anything in the video")
    }

    func testSeparateStretchesStaySeparate() {
        let finding = TimelineAggregator.aggregate(analyzerID: "clone", frames: frames(["clone": ([1: 80, 8: 55, 9: 60], "No duplicated regions detected.")]), plan: plan)
        XCTAssertEqual(finding?.indicators.map(\.timeRanges), [[TimeRange(start: 1, end: 2, firstFrame: 30, lastFrame: 59)], [TimeRange(start: 8, end: 10, firstFrame: 240, lastFrame: 299)]])
        XCTAssertTrue(finding?.indicators.first?.message.hasPrefix("Frame 30: ") ?? false)
    }

    func testChecksThatJudgedNoFrameAreNeverClean() throws {
        let analyzed = frames([
            "prnu": ([:], "PRNU analysis not assessed: the image is too flat."),
            "noiselevel": ([:], "Noise-level consistency is not applicable to this image."),
            "clone": ([:], "Could not run Clone Detection: out of memory"),
        ])
        XCTAssertEqual(try XCTUnwrap(TimelineAggregator.aggregate(analyzerID: "prnu", frames: analyzed, plan: plan)).summary,
                       "Not assessed in any sampled frame: PRNU analysis not assessed: the image is too flat.")
        let statuses = try ["prnu", "noiselevel", "clone"].map { DetectorStatus.classify(try XCTUnwrap(TimelineAggregator.aggregate(analyzerID: $0, frames: analyzed, plan: plan))) }
        XCTAssertEqual(statuses, [.notAssessed, .notApplicable, .failed])
        XCTAssertNil(TimelineAggregator.aggregate(analyzerID: "ela", frames: analyzed, plan: plan), "a check that never ran (disabled in the config) is left out")
    }

    func testACleanCheckNotesFramesItCouldNotJudge() throws {
        var analyzed = frames(["prnu": ([:], "No sensor-noise inconsistency detected.")])
        analyzed[3] = FrameAnalysis(sample: 3, frameNumber: 90, time: 3, overallScore: 0, findings: [.clean(analyzerID: "prnu", summary: "PRNU analysis not assessed: too dark.")])
        let finding = try XCTUnwrap(TimelineAggregator.aggregate(analyzerID: "prnu", frames: analyzed, plan: plan))
        XCTAssertEqual(DetectorStatus.classify(finding), .clean)
        XCTAssertEqual(finding.summary, "Nothing found in 11 of 12 sampled frames examined (highest frame score 0/100).")
        XCTAssertEqual(finding.indicators.map(\.message), ["1 of 12 sampled frames couldn't be judged by this check."])
    }

    func testNotApplicableChecksAreListedOnce() {
        let findings = TimelineAggregator.videoFindings(frames: frames(["cfa": ([:], "No demosaicing inconsistency detected.")]), analyzerIDs: ["cfa"],
                                                        notApplicable: [("metadata", "Decoded video frames carry no EXIF metadata or embedded thumbnail; metadata is not applicable.")], plan: plan)
        XCTAssertEqual(findings.map(\.analyzerID), ["cfa", "metadata"])
        XCTAssertEqual(findings.map(DetectorStatus.classify), [.clean, .notApplicable])
    }

    // MARK: - Timeline and explanation

    private func gopFinding(at frame: Int) -> AnalyzerFinding {
        let time = Double(frame) / 30
        return AnalyzerFinding(analyzerID: "gop", score: 45, summary: "Found 1 irregularity in the encoding structure (an unexpected keyframe).",
                               indicators: [Indicator(message: "A keyframe at frame \(frame) comes early.", weight: 45, timeRanges: [TimeRange(start: time, end: time + 1.0 / 30, firstFrame: frame, lastFrame: frame)])])
    }

    func testOverlappingStretchesFromDifferentChecksShareASegment() throws {
        let analyzed = frames(["cfa": ([4: 60, 5: 70, 6: 65, 10: 55], "No demosaicing inconsistency detected.")])
        let findings = TimelineAggregator.videoFindings(frames: analyzed, analyzerIDs: ["cfa"], notApplicable: [], plan: plan) + [gopFinding(at: 150)]
        let timeline = VideoTimeline.build(findings: findings, frames: analyzed, duration: plan.duration)

        XCTAssertEqual(timeline.segments.count, 2)
        let first = timeline.segments[0]
        XCTAssertEqual(first.analyzerIDs, ["cfa", "gop"])
        XCTAssertEqual(first.timeRange.start, 4, accuracy: 1e-9)
        XCTAssertEqual(first.timeRange.end, 7, accuracy: 1e-9)
        XCTAssertEqual(first.peakScore, 70)
        XCTAssertTrue(first.observations.contains { $0.hasPrefix("[gop] A keyframe at frame 150") })
        XCTAssertEqual(timeline.segments[1].analyzerIDs, ["cfa"])
        XCTAssertEqual(timeline.duration, 12, accuracy: 1e-9)
        XCTAssertEqual(timeline.samples.count, 12)
        XCTAssertEqual(timeline.samples[5].flaggedAnalyzers, ["cfa"])
        XCTAssertTrue(timeline.samples[0].flaggedAnalyzers.isEmpty)
    }

    func testTheVideoExplanationBoostsAgreeingChecksOnTheTimeline() throws {
        let analyzed = frames(["cfa": ([4: 60, 5: 70, 6: 65], "No demosaicing inconsistency detected.")])
        let findings = TimelineAggregator.videoFindings(frames: analyzed, analyzerIDs: ["cfa"], notApplicable: [], plan: plan) + [gopFinding(at: 150)]
        let report = ReportExplainer(catalog: VideoDetectors.catalog, subject: .video).explain(SuspicionScorer().score(findings))

        let confidence = try XCTUnwrap(report.confidence)
        let agreement = try XCTUnwrap(confidence.timelineAgreements.first)
        XCTAssertEqual(agreement.analyzerIDs, ["cfa", "gop"])
        XCTAssertEqual(agreement.families, [.demosaicing, .encodingStructure])
        XCTAssertTrue(agreement.applied)
        XCTAssertEqual(agreement.timeRange.firstFrame, 150)

        // cfa 0.7 x 0.7 = 0.49, gop 45/95 x 0.5 = 0.2368: mean 0.3634, boost 0.1817.
        let cfa: Double = 0.49
        let gop: Double = 45.0 / 95 * 0.5
        let expected: Double = 1 - (1 - cfa) * (1 - gop)
        let boost: Double = 0.5 * (cfa + gop) / 2
        XCTAssertEqual(confidence.score, 100 * (1 - (1 - expected) * (1 - boost)), accuracy: 0.05)

        let explanation = try XCTUnwrap(report.explanation)
        XCTAssertTrue(explanation.headline.contains("video"), explanation.headline)
        let lead = try XCTUnwrap(explanation.keyFindings.first)
        XCTAssertEqual(lead.analyzerIDs, ["cfa", "gop"])
        XCTAssertTrue(lead.text.hasPrefix("At 5.0 s (frame 150), the video was flagged by"), lead.text)
        XCTAssertTrue(lead.text.contains("the encoding-structure check"), lead.text)
        XCTAssertTrue(explanation.keyFindings.contains { $0.text.contains("When: from 4.0 s to 7.0 s (frames 120-209)") }, "\(explanation.keyFindings.map(\.text))")
    }

    func testRuns() {
        XCTAssertEqual(TimelineAggregator.runs(of: [6, 0, 1, 2, 5]), [[0, 1, 2], [5, 6]])
        XCTAssertEqual(TimelineAggregator.runs(of: []), [])
    }
}
