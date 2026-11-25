import XCTest
@testable import ForensicLens

/// The narrative for findings that span parts of a video, and config
/// sections that belong to optional modules.
final class TimelineNarrativeTests: XCTestCase {
    private let segment = TimeRange(start: 12, end: 18, firstFrame: 360, lastFrame: 539)

    private func flagged(_ id: String, _ score: Double, _ ranges: [TimeRange]) -> AnalyzerFinding {
        AnalyzerFinding(analyzerID: id, score: score, summary: "\(id) flagged something.",
                        indicators: [Indicator(message: "\(id) indicator", weight: score, timeRanges: ranges)])
    }

    private func explain(_ findings: [AnalyzerFinding], subject: NarrativeSubject, verbosity: NarrativeVerbosity = .brief) -> ReportExplanation {
        let confidence = ConfidenceCalibrator().calibrate(findings)
        return NarrativeGenerator(verbosity: verbosity, subject: subject).explain(findings: findings, confidence: confidence)
    }

    // MARK: - Describing time

    func testTimeRangesAreDescribedInSecondsWithFrameNumbers() {
        XCTAssertEqual(TimeRangeDescriber.describe(segment), "from 12.0 s to 18.0 s (frames 360-539)")
        XCTAssertEqual(TimeRangeDescriber.describe(TimeRange(start: 4.2, end: 4.23, firstFrame: 126, lastFrame: 126)), "at 4.2 s (frame 126)")
        XCTAssertEqual(TimeRangeDescriber.describe(TimeRange(start: 1, end: 2.5)), "from 1.0 s to 2.5 s")
        XCTAssertEqual(TimeRangeDescriber.timestamp(62.5), "1:02.5")
        XCTAssertEqual(TimeRangeDescriber.timestamp(605), "10:05.0")
        XCTAssertEqual(TimeRangeDescriber.timestamp(-3), "0.0 s")
        XCTAssertTrue(TimeRangeDescriber.list([segment, segment, segment, segment], limit: 2).hasSuffix("and 2 more stretches"))
    }

    func testTouchingRangesMergeIntoOneStretch() {
        let merged = TimeRangeDescriber.merged([TimeRange(start: 4, end: 6), TimeRange(start: 0, end: 2), TimeRange(start: 2, end: 4), TimeRange(start: 8, end: 9)])
        XCTAssertEqual(merged, [TimeRange(start: 0, end: 6), TimeRange(start: 8, end: 9)])
    }

    // MARK: - Video narrative

    func testVideoNarrativeLeadsWithTheAgreeingStretch() throws {
        let explanation = explain([flagged("cfa", 60, [segment]), flagged("clone", 60, [TimeRange(start: 13, end: 17)])], subject: .video)
        XCTAssertTrue(explanation.headline.contains("video"), explanation.headline)
        XCTAssertTrue(explanation.summary.contains("this video"), explanation.summary)
        XCTAssertTrue(explanation.summary.contains("same part of the video"), explanation.summary)

        let first = try XCTUnwrap(explanation.keyFindings.first)
        XCTAssertEqual(first.analyzerIDs, ["cfa", "clone"])
        XCTAssertEqual(first.timeRanges.count, 1)
        XCTAssertTrue(first.text.hasPrefix("From 13.0 s to 17.0 s"), first.text)
        XCTAssertTrue(first.text.contains("color-pattern") && first.text.contains("copy-paste"), first.text)
    }

    func testEachFlaggedCheckSaysWhenInTheVideo() throws {
        let explanation = explain([flagged("noiselevel", 60, [segment, TimeRange(start: 30, end: 31)])], subject: .video, verbosity: .full)
        let finding = try XCTUnwrap(explanation.keyFindings.first { $0.analyzerIDs == ["noiselevel"] })
        XCTAssertTrue(finding.text.contains("When: from 12.0 s to 18.0 s (frames 360-539) and from 30.0 s to 31.0 s"), finding.text)
        XCTAssertFalse(finding.text.contains("Detail:"), "time ranges replace the quoted detail")
        XCTAssertEqual(finding.timeRanges.count, 2)

        let walkthrough = try XCTUnwrap(explanation.walkthrough.first)
        XCTAssertTrue(walkthrough.text.contains("When: from 12.0 s"), walkthrough.text)
        XCTAssertTrue(explanation.caveats.contains { $0.contains("untouched videos") }, "\(explanation.caveats)")
    }

    func testImageNarrativeWordingIsUnchanged() {
        let explanation = explain([AnalyzerFinding(analyzerID: "clone", score: 90, summary: "Copied.", indicators: [])], subject: .image)
        XCTAssertTrue(explanation.headline.contains("this image"), explanation.headline)
        XCTAssertTrue(explanation.summary.contains("could examine this image"), explanation.summary)
        XCTAssertFalse(explanation.summary.contains("video"))
        XCTAssertEqual(explanation, NarrativeGenerator().explain(findings: [AnalyzerFinding(analyzerID: "clone", score: 90, summary: "Copied.", indicators: [])],
                                                                 confidence: ConfidenceCalibrator().calibrate([AnalyzerFinding(analyzerID: "clone", score: 90, summary: "Copied.", indicators: [])])))
    }

    func testCatalogSuppliesWordingForChecksTheCoreDoesNotKnow() {
        let catalog = DetectorCatalog.builtIn.adding(
            profiles: [DetectorProfile(analyzerID: "custom", family: .other, scoreCeiling: 50, localizes: false, reliability: 0.8, reliabilityNote: "test")],
            wordings: [DetectorWording(analyzerID: "custom", name: "the custom check", looksFor: "looks for custom things", flagMeaning: "Custom flag.", caveat: "Custom caveat.")]
        )
        let finding = AnalyzerFinding(analyzerID: "custom", score: 50, summary: "Custom.", indicators: [])
        let confidence = ConfidenceCalibrator(catalog: catalog).calibrate([finding])
        XCTAssertEqual(confidence.score, 80, accuracy: 0.05, "1.0 normalized against the catalog's ceiling of 50, x 0.8")
        let explanation = NarrativeGenerator(catalog: catalog).explain(findings: [finding], confidence: confidence)
        XCTAssertTrue(explanation.keyFindings.first?.text.hasPrefix("The custom check found a strong signal. Custom flag.") ?? false, "\(explanation.keyFindings)")
        XCTAssertEqual(catalog.profile(for: "clone").reliability, 0.95, "built-in profiles are kept")
    }

    // MARK: - Module config sections

    func testModuleSectionsAreKeptRawForTheirModule() throws {
        let config = try ConfigLoader.parse("""
        prnu:
          blockSize: 32
        video:
          sampleEverySeconds: 2.5
          crossFramePRNU: false
        """)
        XCTAssertEqual(config.prnu.blockSize, 32)
        XCTAssertEqual(config.moduleSettings["video"], ["sampleEverySeconds": "2.5", "crossFramePRNU": "false"])
        XCTAssertTrue(ConfigLoader.moduleSections.contains("video"))
        XCTAssertThrowsError(try ConfigLoader.parse("audio:\n  enabled: true")) { error in
            XCTAssertEqual(error as? ConfigError, .unknownKey(section: "audio", key: "enabled"), "other unknown sections are still rejected")
        }
        XCTAssertTrue(ForensicLensConfig.default.moduleSettings.isEmpty)
    }
}
