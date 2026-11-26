import XCTest
import ForensicLens
@testable import VideoForensics

/// Encoding-structure analysis on synthetic packet sequences: what a camera
/// writes, and what cutting, inserting, splicing, and joining do to it.
final class GOPAnomalyTests: XCTestCase {
    private let fps = 30.0

    /// A stream's packets in decode order. Keyframes come every `gop` frames,
    /// restarting the count at each frame in `restarts`; `keyframeSpacing`
    /// overrides the spacing from a frame on. With `bFrames`, frames inside a
    /// group are stored out of display order (except in `withoutBFrames`).
    private func stream(frames: Int, gop: Int = 12, restarts: [Int] = [], spacing keyframeSpacing: [(from: Int, gop: Int)] = [],
                        bFrames: Bool = false, withoutBFrames: Range<Int> = 0..<0, timeShift: (Int) -> Double = { _ in 0 }) -> [PacketRecord] {
        var keyframes = Set<Int>()
        var nextKeyframe = 0
        for frame in 0..<frames {
            let currentGOP = keyframeSpacing.last { $0.from <= frame }?.gop ?? gop
            if restarts.contains(frame) || keyframeSpacing.contains(where: { $0.from == frame }) { nextKeyframe = frame }
            if frame == nextKeyframe {
                keyframes.insert(frame)
                nextKeyframe = frame + currentGOP
            }
        }

        var packets: [PacketRecord] = []
        var groupStart = 0
        for index in 0..<frames {
            if keyframes.contains(index) { groupStart = index }
            let position = index - groupStart
            let groupEnd = (index + 1..<frames).first { keyframes.contains($0) } ?? frames
            var displayIndex = index
            if bFrames, !withoutBFrames.contains(index), position > 0 {
                if position % 2 == 1, groupStart + position + 1 < groupEnd {
                    displayIndex = index + 1
                } else if position % 2 == 0 {
                    displayIndex = index - 1
                }
            }
            let pts = Double(displayIndex) / fps + timeShift(displayIndex)
            let dts = Double(index) / fps + timeShift(index) - (bFrames ? 1 / fps : 0)
            packets.append(PacketRecord(index: index, pts: pts, dts: dts, duration: 1 / fps, size: keyframes.contains(index) ? 40_000 : 6_000, isKeyframe: keyframes.contains(index)))
        }
        return packets
    }

    private func analyze(_ packets: [PacketRecord], intraOnly: Bool = false) -> GOPAnalysis {
        GOPAnomalyDetector.analyze(PacketTimeline(packets: packets, frameRate: fps), intraOnly: intraOnly)
    }

    // MARK: - Untouched streams

    func testARegularCameraStreamHasNoAnomalies() {
        let analysis = analyze(stream(frames: 300))
        XCTAssertTrue(analysis.anomalies.isEmpty, "\(analysis.anomalies)")
        XCTAssertEqual(analysis.summary.regularKeyframeInterval, 12)
        XCTAssertEqual(analysis.summary.regularIntervalShare, 1)
        XCTAssertEqual(analysis.summary.keyframeCount, 25)
        XCTAssertFalse(analysis.summary.usesFrameReordering)

        let finding = GOPFinding.finding(from: analysis)
        XCTAssertEqual(finding.score, 0)
        XCTAssertEqual(DetectorStatus.classify(finding), .clean)
        XCTAssertTrue(finding.summary.contains("regularly one every 12 frames (0.4 s)"), finding.summary)
    }

    func testBFramesAreRecognizedAndAreNotAnAnomaly() {
        let analysis = analyze(stream(frames: 300, bFrames: true))
        XCTAssertTrue(analysis.summary.usesFrameReordering)
        XCTAssertTrue(analysis.anomalies.isEmpty, "\(analysis.anomalies)")
        XCTAssertTrue(GOPFinding.finding(from: analysis).summary.hasSuffix("with B-frames."))
    }

    func testAdaptiveKeyframesAreNotJudged() {
        // Scene-cut keyframes: no spacing dominates.
        let packets = stream(frames: 140, restarts: [10, 35, 42, 82, 100, 133])
            .map { PacketRecord(index: $0.index, pts: $0.pts, dts: $0.dts, size: $0.size, isKeyframe: [0, 10, 35, 42, 82, 100, 133].contains($0.index)) }
        let analysis = analyze(packets)
        XCTAssertTrue(analysis.anomalies.isEmpty, "\(analysis.anomalies)")
        XCTAssertTrue(analysis.skippedChecks.contains { $0.contains("placed adaptively") }, "\(analysis.skippedChecks)")
        XCTAssertNil(GOPFinding.finding(from: analysis).summary.range(of: "regularly"))
    }

    // MARK: - Edits

    func testAnEncoderRestartMidStreamShowsAsAnEarlyKeyframe() throws {
        // Keyframes every 12 frames until 144, then a fresh cadence from 150.
        let analysis = analyze(stream(frames: 300, restarts: [150]))
        let anomaly = try XCTUnwrap(analysis.anomalies.first)
        XCTAssertEqual(analysis.anomalies.count, 1, "\(analysis.anomalies)")
        XCTAssertEqual(anomaly.kind, .earlyKeyframe)
        XCTAssertTrue(anomaly.message.hasPrefix("A keyframe at frame 150 (5.0 s) comes only 6 frames after the previous one"), anomaly.message)
        XCTAssertEqual(anomaly.timeRange.firstFrame, 150)
        XCTAssertEqual(anomaly.timeRange.start, 5, accuracy: 1e-9)
        XCTAssertGreaterThan(anomaly.timeRange.duration, 0, "at least one frame long, so it can line up with other checks")
    }

    func testASegmentEncodedWithDifferentSettingsShowsAsACadenceChange() throws {
        // 0-119 and 180-299 every 12 frames; the spliced 120-179 every 15.
        let analysis = analyze(stream(frames: 300, spacing: [(from: 120, gop: 15), (from: 180, gop: 12)]))
        XCTAssertEqual(analysis.anomalies.map(\.kind), [.keyframeCadenceChange], "\(analysis.anomalies)")
        let anomaly = try XCTUnwrap(analysis.anomalies.first)
        XCTAssertTrue(anomaly.message.contains("From frame 120 to frame 180, keyframes come every 15 frames instead of every 12"), anomaly.message)
        XCTAssertEqual(anomaly.timeRange.start, 4, accuracy: 1e-9)
        XCTAssertEqual(anomaly.timeRange.end, 6, accuracy: 1e-9)
    }

    func testCutOutFramesLeaveATimestampGap() throws {
        // One second of frames removed after frame 149, stream-copied.
        let analysis = analyze(stream(frames: 300, timeShift: { $0 >= 150 ? 1 : 0 }))
        let gap = try XCTUnwrap(analysis.anomalies.first { $0.kind == .timestampGap })
        XCTAssertEqual(analysis.anomalies.count, 1)
        XCTAssertTrue(gap.message.hasPrefix("About 1.0 s of time is missing between frames 149 and 150"), gap.message)
        XCTAssertEqual(gap.timeRange.firstFrame, 149)
        XCTAssertEqual(gap.timeRange.lastFrame, 150)
    }

    func testJoiningTwoRecordingsWithoutRetimingIsCaught() throws {
        let first = stream(frames: 60)
        let second = stream(frames: 60).map { PacketRecord(index: $0.index + 60, pts: $0.pts, dts: $0.dts, size: $0.size, isKeyframe: $0.isKeyframe) }
        let analysis = analyze(first + second)
        let regression = try XCTUnwrap(analysis.anomalies.first { $0.kind == .timestampRegression })
        XCTAssertTrue(regression.message.contains("packet 60"), regression.message)
        let duplicates = analysis.anomalies.filter { $0.kind == .duplicateTimestamp }
        XCTAssertEqual(duplicates.count, GOPAnomalyDetector.maximumAnomaliesPerKind, "60 repeated timestamps, listed 5 at a time")
        XCTAssertTrue(duplicates.last?.message.hasSuffix("(55 more like this are not listed.)") ?? false)
    }

    func testAStretchWithoutTheRestsBFramesIsCaught() throws {
        let analysis = analyze(stream(frames: 300, bFrames: true, withoutBFrames: 120..<180))
        let change = try XCTUnwrap(analysis.anomalies.first)
        XCTAssertEqual(analysis.anomalies.map(\.kind), [.predictionChange])
        XCTAssertEqual(change.timeRange.firstFrame, 120)
        XCTAssertEqual(change.timeRange.lastFrame, 179)
        XCTAssertTrue(change.message.contains("without the B-frames the rest of the video uses"), change.message)
    }

    func testCorruptPacketsAreReported() throws {
        var packets = stream(frames: 120)
        packets[70] = PacketRecord(index: 70, pts: packets[70].pts, dts: packets[70].dts, size: 12, isKeyframe: false, isCorrupt: true)
        let anomaly = try XCTUnwrap(analyze(packets).anomalies.first)
        XCTAssertEqual(anomaly.kind, .corruptPackets)
        XCTAssertTrue(anomaly.message.hasPrefix("1 packet is flagged as corrupt"), anomaly.message)
    }

    // MARK: - Limits

    func testIntraOnlyCodecsSkipTheKeyframeRulesButNotTheTimestamps() throws {
        let packets = stream(frames: 90, gop: 1, timeShift: { $0 >= 45 ? 0.5 : 0 })
        let analysis = analyze(packets, intraOnly: true)
        XCTAssertEqual(analysis.anomalies.map(\.kind), [.timestampGap])
        XCTAssertEqual(analysis.skippedChecks, ["keyframe placement and prediction structure (every frame of this codec is a keyframe)"])
        XCTAssertTrue(GOPFinding.finding(from: analysis).indicators.contains { $0.message.contains("an intra-only codec") })
    }

    func testTooShortAStreamIsNotAssessed() {
        let analysis = analyze(stream(frames: 1))
        XCTAssertEqual(analysis.notAssessedReason, "the stream has fewer than 2 frames")
        XCTAssertEqual(DetectorStatus.classify(GOPFinding.finding(from: analysis)), .notAssessed)
        XCTAssertTrue(analyze(stream(frames: 30)).skippedChecks.contains { $0.contains("too few keyframes") })
    }

    func testAnomaliesCombineIntoTheFindingScore() throws {
        let analysis = analyze(stream(frames: 300, restarts: [150], timeShift: { $0 >= 250 ? 1 : 0 }))
        XCTAssertEqual(Set(analysis.anomalies.map(\.kind)), [.earlyKeyframe, .timestampGap])
        let finding = GOPFinding.finding(from: analysis)
        XCTAssertEqual(finding.score, 67, accuracy: 1e-9, "1 - (1 - 0.45) x (1 - 0.40)")
        XCTAssertEqual(DetectorStatus.classify(finding), .flagged)
        XCTAssertEqual(finding.summary, "Found 2 irregularities in the encoding structure (an unexpected keyframe, missing time).")
        XCTAssertEqual(finding.indicators.filter { !$0.timeRanges.isEmpty }.count, 2)

        let many = (0..<20).map { _ in GOPAnomaly(kind: .timestampGap, message: "", weight: 50, timeRange: TimeRange(start: 0, end: 1)) }
        XCTAssertEqual(GOPAnomalyDetector.score(many), 95, "the encoding structure alone never reaches certainty")
        XCTAssertEqual(GOPAnomalyDetector.score([]), 0)
    }
}
