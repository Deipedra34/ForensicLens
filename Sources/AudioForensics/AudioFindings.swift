import Foundation
import ForensicLens

/// Turns the audio checks' results into findings, in the same shape every
/// image and video check reports in, with time ranges where they point at
/// a stretch of the track. Calibration, the narrative, the timeline, and
/// every renderer then treat them like any other check.
public enum AudioFindings {
    /// Waveform discontinuities (`WaveformDiscontinuityDetector`).
    public static let spliceID = "audiosplice"
    /// Re-encoding traces: bandwidth, bitrate, earlier encodes.
    public static let codecID = "audiocodec"
    /// Background-noise consistency (`NoiseFloorConsistency`).
    public static let noiseID = "audionoise"

    public static let allIDs = [spliceID, codecID, noiseID]

    /// Half-width (seconds) of the time range a single point in time gets,
    /// so it can overlap with other checks' ranges on the timeline.
    public static let pointHalfWidth = 0.02

    // MARK: - Waveform discontinuities

    public static func splice(_ result: WaveformDiscontinuityResult) -> AnalyzerFinding {
        if let reason = result.notAssessedReason {
            return AnalyzerFinding(analyzerID: spliceID, score: 0, summary: "Waveform continuity not assessed: \(reason).", indicators: [])
        }
        guard let strongest = result.discontinuities.first else {
            return AnalyzerFinding(analyzerID: spliceID, score: 0, summary: "The waveform is continuous: no instantaneous break anywhere in the track.", indicators: [])
        }
        var indicators = result.discontinuities.map { discontinuity -> Indicator in
            var parts = ["the signal jumps within a single sample"]
            if abs(discontinuity.levelChange) >= WaveformDiscontinuityDetector.levelChangeThreshold {
                parts.append("the level changes by \(signedDecibels(discontinuity.levelChange))")
            }
            if discontinuity.envelopeChange >= max(WaveformDiscontinuityDetector.minimumEnvelopeChange, 2 * result.typicalEnvelopeChange) {
                parts.append("the spectrum changes shape (\(decibels(discontinuity.envelopeChange)), against \(decibels(result.typicalEnvelopeChange)) between neighboring stretches elsewhere)")
            }
            return Indicator(
                message: "A break in the waveform at \(TimeRangeDescriber.timestamp(discontinuity.time)): \(joined(parts)).",
                weight: discontinuity.weight,
                timeRanges: [point(discontinuity.time)]
            )
        }
        if result.totalFound > result.discontinuities.count {
            indicators.append(Indicator(message: "\(result.totalFound - result.discontinuities.count) weaker breaks are not listed.", weight: 0))
        }
        let count = result.totalFound
        return AnalyzerFinding(
            analyzerID: spliceID,
            score: combined(result.discontinuities.map(\.weight)),
            summary: "Found \(count) break\(count == 1 ? "" : "s") in the waveform, the strongest at \(TimeRangeDescriber.timestamp(strongest.time)).",
            indicators: indicators
        )
    }

    // MARK: - Background noise

    public static func noise(_ result: NoiseFloorResult) -> AnalyzerFinding {
        if let reason = result.notAssessedReason {
            return AnalyzerFinding(analyzerID: noiseID, score: 0, summary: "Background-noise consistency not assessed: \(reason).", indicators: [])
        }
        let floor = "\(decibels(result.baseline))FS"
        guard !result.segments.isEmpty else {
            return AnalyzerFinding(analyzerID: noiseID, score: 0,
                                   summary: "The background noise stays consistent (a floor of about \(floor), varying by \(decibels(result.spread))).",
                                   indicators: [])
        }
        let indicators = result.segments.map { segment -> Indicator in
            let range = TimeRange(start: segment.start, end: segment.end)
            let direction = segment.difference > 0 ? "louder" : "quieter"
            return Indicator(
                message: "\(capitalized(TimeRangeDescriber.describe(range))), the background noise is \(decibels(abs(segment.difference))) \(direction) than in the rest of the recording (\(decibels(segment.level))FS against \(floor)).",
                weight: segment.weight,
                timeRanges: [range]
            )
        }
        let count = result.segments.count
        return AnalyzerFinding(
            analyzerID: noiseID,
            score: combined(result.segments.map(\.weight)),
            summary: "Found \(count) stretch\(count == 1 ? "" : "es") whose background noise doesn't match the rest of the recording.",
            indicators: indicators
        )
    }

    // MARK: - Helpers

    /// A short range around a point in time.
    static func point(_ time: Double) -> TimeRange {
        TimeRange(start: max(0, time - pointHalfWidth), end: time + pointHalfWidth)
    }

    /// 1 - prod(1 - weight), as a score capped at 90: several independent
    /// signs add up, but no audio check alone is conclusive.
    static func combined(_ weights: [Double]) -> Double {
        let clean = weights.reduce(1.0) { $0 * (1 - min(max($1, 0), 100) / 100) }
        return min(90, (1 - clean) * 100)
    }

    static func decibels(_ value: Double) -> String {
        String(format: "%.1f dB", value)
    }

    static func signedDecibels(_ value: Double) -> String {
        String(format: "%+.1f dB", value)
    }

    static func kilohertz(_ hertz: Double) -> String {
        String(format: "%.1f kHz", hertz / 1000)
    }

    static func joined(_ parts: [String]) -> String {
        switch parts.count {
        case 0: return ""
        case 1: return parts[0]
        default: return parts.dropLast().joined(separator: ", ") + ", and " + (parts.last ?? "")
        }
    }

    static func capitalized(_ text: String) -> String {
        guard let first = text.first else { return text }
        return first.uppercased() + text.dropFirst()
    }
}
