import ForensicLens

/// Folds each image check's per-frame findings into one finding for the
/// whole video, carrying the stretches of video where it flagged something.
///
/// The video-level finding has the same shape as an image finding, so the
/// calibrated confidence, the narrative, and the renderers handle it as they
/// would a photo's -- with time ranges where a photo's findings have
/// regions:
///
/// - **Flagged** in any sampled frame: the score of the strongest frame,
///   and one indicator per run of consecutive flagged samples, covering the
///   stretch of video those samples stand for (see
///   `FrameSamplingPlan.representedRange`).
/// - **Clean** if it examined at least one frame and flagged none.
/// - Otherwise **not applicable**, **not assessed**, or **failed**, as the
///   frames' own findings say, so a check that couldn't judge any frame
///   never counts as having found the video clean.
///
/// Per-frame regions are left out of the video-level finding (they point
/// at places in individual frames, not in the video); they remain in each
/// frame's own findings in the report.
public enum TimelineAggregator {
    /// One video-level finding per check in `analyzerIDs` that ran on at
    /// least one frame, followed by one per not-applicable check.
    public static func videoFindings(frames: [FrameAnalysis], analyzerIDs: [String], notApplicable: [(analyzerID: String, reason: String)], plan: FrameSamplingPlan) -> [AnalyzerFinding] {
        let aggregated = analyzerIDs.compactMap { aggregate(analyzerID: $0, frames: frames, plan: plan) }
        let inapplicable = notApplicable.map { AnalyzerFinding.clean(analyzerID: $0.analyzerID, summary: $0.reason) }
        return aggregated + inapplicable
    }

    /// The video-level finding for `analyzerID`, or `nil` if no frame has
    /// a finding from it (it's disabled in the config).
    public static func aggregate(analyzerID: String, frames: [FrameAnalysis], plan: FrameSamplingPlan) -> AnalyzerFinding? {
        var perFrame: [(frame: FrameAnalysis, finding: AnalyzerFinding, status: DetectorStatus)] = []
        for frame in frames {
            guard let finding = frame.findings.first(where: { $0.analyzerID == analyzerID }) else { continue }
            perFrame.append((frame: frame, finding: finding, status: DetectorStatus.classify(finding)))
        }
        guard let first = perFrame.first else { return nil }
        let total = perFrame.count
        let flagged = perFrame.filter { $0.status == .flagged }
        let clean = perFrame.filter { $0.status == .clean }
        let unjudged = total - flagged.count - clean.count

        if !flagged.isEmpty {
            var indicators = runs(of: flagged.map { $0.frame.sample }).compactMap { run -> Indicator? in
                let members = flagged.filter { run.contains($0.frame.sample) }
                guard let strongest = members.max(by: { $0.finding.score < $1.finding.score }) else { return nil }
                let ranges = run.compactMap { plan.representedRange(ofSample: $0) }
                guard let range = TimeRange.spanning(ranges) else { return nil }
                let count = members.count
                let label = count == 1 ? "Frame \(strongest.frame.frameNumber)" : "\(count) sampled frames \(TimeRangeDescriber.describe(range))"
                return Indicator(
                    message: "\(label): \(strongest.finding.summary) (score \(Int(strongest.finding.score.rounded()))/100 at frame \(strongest.frame.frameNumber), \(TimeRangeDescriber.timestamp(strongest.frame.time)))",
                    weight: strongest.finding.score,
                    timeRanges: [range]
                )
            }
            if unjudged > 0 {
                indicators.append(Indicator(message: "\(unjudged) of \(total) sampled frames couldn't be judged by this check.", weight: 0))
            }
            let peak = flagged.max(by: { $0.finding.score < $1.finding.score }) ?? flagged[0]
            let allRanges = TimeRangeDescriber.merged(flagged.compactMap { plan.representedRange(ofSample: $0.frame.sample) })
            return AnalyzerFinding(
                analyzerID: analyzerID,
                score: peak.finding.score,
                summary: "Flagged \(flagged.count) of \(total) sampled frames, \(TimeRangeDescriber.list(allRanges)); strongest at frame \(peak.frame.frameNumber) (\(TimeRangeDescriber.timestamp(peak.frame.time))).",
                indicators: indicators
            )
        }

        if !clean.isEmpty {
            let highest = clean.map { $0.finding.score }.max() ?? 0
            var indicators: [Indicator] = []
            if unjudged > 0 {
                indicators.append(Indicator(message: "\(unjudged) of \(total) sampled frames couldn't be judged by this check.", weight: 0))
            }
            return AnalyzerFinding(
                analyzerID: analyzerID,
                score: 0,
                summary: "Nothing found in \(clean.count) of \(total) sampled frames examined (highest frame score \(Int(highest.rounded()))/100).",
                indicators: indicators
            )
        }

        // No frame could be judged: say why, in the words the frames used.
        let statuses = Set(perFrame.map { $0.status })
        let summary: String
        if statuses == [.failed] {
            summary = "Could not run on any sampled frame: \(first.finding.summary)"
        } else if statuses == [.notApplicable] {
            summary = "Not applicable to any sampled frame: \(first.finding.summary)"
        } else {
            let example = perFrame.first { $0.status == .notAssessed }?.finding.summary ?? first.finding.summary
            summary = "Not assessed in any sampled frame: \(example)"
        }
        return AnalyzerFinding(analyzerID: analyzerID, score: 0, summary: summary, indicators: [])
    }

    /// Consecutive runs of sample indices: [0, 1, 2, 5, 6] -> [[0, 1, 2], [5, 6]].
    static func runs(of samples: [Int]) -> [[Int]] {
        var runs: [[Int]] = []
        for sample in samples.sorted() {
            if let last = runs.last?.last, sample == last + 1 {
                runs[runs.count - 1].append(sample)
            } else {
                runs.append([sample])
            }
        }
        return runs
    }
}
