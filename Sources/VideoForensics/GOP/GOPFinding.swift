import ForensicLens

/// Turns a `GOPAnalysis` into the `gop` finding of a video report, in the
/// same shape every image analyzer reports in, so calibration, the
/// narrative, and every renderer treat it like any other check.
public enum GOPFinding {
    public static let analyzerID = "gop"
    public static let displayName = "Encoding Structure"

    public static func finding(from analysis: GOPAnalysis) -> AnalyzerFinding {
        if let reason = analysis.notAssessedReason {
            return AnalyzerFinding(analyzerID: analyzerID, score: 0, summary: "Encoding structure not assessed: \(reason).", indicators: [])
        }

        var indicators = analysis.anomalies.map { anomaly in
            Indicator(message: anomaly.message, weight: anomaly.weight, timeRanges: [anomaly.timeRange])
        }
        indicators.append(Indicator(message: structureDescription(analysis.summary), weight: 0))
        for skipped in analysis.skippedChecks {
            indicators.append(Indicator(message: "Not checked: \(skipped).", weight: 0))
        }

        guard !analysis.anomalies.isEmpty else {
            return AnalyzerFinding(analyzerID: analyzerID, score: 0, summary: "The encoding structure is regular: \(structureDescription(analysis.summary)).", indicators: indicators)
        }
        let count = analysis.anomalies.count
        let kinds = orderedKinds(analysis.anomalies).map(kindDescription).joined(separator: ", ")
        return AnalyzerFinding(
            analyzerID: analyzerID,
            score: GOPAnomalyDetector.score(analysis.anomalies),
            summary: "Found \(count) irregularit\(count == 1 ? "y" : "ies") in the encoding structure (\(kinds)).",
            indicators: indicators
        )
    }

    /// "312 frames in 26 groups of pictures, a keyframe every 12 frames (0.5 s), with B-frames".
    static func structureDescription(_ summary: GOPSummary) -> String {
        var parts = ["\(summary.packetCount) frame\(summary.packetCount == 1 ? "" : "s")"]
        if summary.intraOnly {
            parts.append("every frame a keyframe (an intra-only codec)")
        } else if let interval = summary.regularKeyframeInterval, (summary.regularIntervalShare ?? 0) >= GOPAnomalyDetector.dominanceThreshold {
            parts.append("\(summary.keyframeCount) keyframe\(summary.keyframeCount == 1 ? "" : "s"), regularly one every \(interval) frames (\(TimeRangeDescriber.timestamp(Double(interval) * summary.frameDuration)))")
        } else {
            parts.append("\(summary.keyframeCount) keyframe\(summary.keyframeCount == 1 ? "" : "s")")
        }
        if summary.usesFrameReordering {
            parts.append("with B-frames")
        }
        return parts.joined(separator: ", ")
    }

    static func orderedKinds(_ anomalies: [GOPAnomaly]) -> [GOPAnomaly.Kind] {
        var seen: [GOPAnomaly.Kind] = []
        for anomaly in anomalies where !seen.contains(anomaly.kind) {
            seen.append(anomaly.kind)
        }
        return seen
    }

    static func kindDescription(_ kind: GOPAnomaly.Kind) -> String {
        switch kind {
        case .earlyKeyframe: return "an unexpected keyframe"
        case .lateKeyframe: return "a missing keyframe"
        case .keyframeCadenceChange: return "a change in keyframe spacing"
        case .timestampGap: return "missing time"
        case .duplicateTimestamp: return "repeated timestamps"
        case .timestampRegression: return "timestamps running backwards"
        case .predictionChange: return "a change in frame prediction"
        case .corruptPackets: return "corrupt packets"
        }
    }
}
