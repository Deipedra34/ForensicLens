/// A stretch of a recording whose background noise doesn't match the rest.
public struct NoiseFloorSegment: Sendable, Equatable, Codable {
    /// Start and end, in seconds.
    public let start: Double
    public let end: Double
    /// The stretch's noise floor and the recording's usual one, in dBFS.
    public let level: Double
    public let baseline: Double
    /// How suspicious this alone is, 0 to 100.
    public let weight: Double

    /// `level - baseline`: positive for a noisier stretch, negative for a
    /// quieter one.
    public var difference: Double {
        level - baseline
    }
}

/// The result of `NoiseFloorConsistency.analyze`.
public struct NoiseFloorResult: Sendable, Equatable {
    /// Each window's noise floor, in dBFS.
    public let levels: [Double]
    /// The recording's usual noise floor (the median) and how much it
    /// normally varies (a robust standard deviation), in dB.
    public let baseline: Double
    public let spread: Double
    /// The difference from the baseline that counted as a mismatch here.
    public let cutoff: Double
    public let segments: [NoiseFloorSegment]
    public let notAssessedReason: String?
}

/// Whether a recording's background noise stays the same throughout.
///
/// Every recording has a noise floor -- room tone, microphone and
/// preamp hiss, a hum -- that stays put while the foreground (speech,
/// music) comes and goes. Audio from another recording carries its own:
/// a quieter or noisier, differently colored background. This is the
/// audio counterpart of the image noise-level consistency check.
///
/// The track is cut into `windowDuration` windows; each window's floor is
/// the `percentile` level of its short frames (the quiet moments between
/// words or notes, where only the background is left). A run of at least
/// `minimumRunWindows` windows whose floor differs from the track's median
/// by at least the cutoff -- `threshold` dB, widened to three times the
/// track's own spread when the floor naturally varies a lot -- is reported,
/// as long as such windows are a minority of the track.
///
/// A genuine change of place or device mid-recording changes the floor
/// too, and a stretch with no pauses at all measures its foreground rather
/// than its background, so this is a supporting signal.
public enum NoiseFloorConsistency {
    public static let defaultThreshold = 6.0
    /// Seconds per window.
    public static let windowDuration = 0.5
    /// Seconds per frame within a window.
    public static let frameDuration = 0.02
    /// Which quantile of a window's frame levels is its floor.
    public static let percentile = 0.1
    /// Windows needed to judge a track at all.
    public static let minimumWindows = 4
    /// Consecutive mismatched windows needed to report a stretch.
    public static let minimumRunWindows = 2

    /// The floor of each `windowDuration` window of `signal`, in dBFS
    /// (a trailing partial window shorter than half a window is dropped).
    public static func floorLevels(_ signal: AudioSignal) -> [Double] {
        let window = max(1, Int(windowDuration * Double(signal.sampleRate)))
        let frame = max(1, Int(frameDuration * Double(signal.sampleRate)))
        var levels: [Double] = []
        var start = 0
        while start + window / 2 <= signal.samples.count, start < signal.samples.count {
            let end = min(signal.samples.count, start + window)
            var frameLevels: [Double] = []
            var position = start
            while position + frame <= end {
                frameLevels.append(signal.level(position..<(position + frame)))
                position += frame
            }
            if !frameLevels.isEmpty {
                frameLevels.sort()
                let index = min(frameLevels.count - 1, Int(Double(frameLevels.count - 1) * percentile))
                levels.append(frameLevels[index])
            }
            start += window
        }
        return levels
    }

    public static func analyze(_ signal: AudioSignal, threshold: Double = defaultThreshold) -> NoiseFloorResult {
        analyze(levels: floorLevels(signal), threshold: threshold)
    }

    /// The consistency of per-window floor `levels` (dBFS, one per
    /// `windowDuration`).
    public static func analyze(levels: [Double], threshold: Double = defaultThreshold) -> NoiseFloorResult {
        guard levels.count >= minimumWindows else {
            return NoiseFloorResult(levels: levels, baseline: 0, spread: 0, cutoff: 0, segments: [],
                                    notAssessedReason: "the track is shorter than \(Int(Double(minimumWindows) * windowDuration)) s")
        }
        guard levels.contains(where: { $0 > AudioSignal.silenceLevel }) else {
            return NoiseFloorResult(levels: levels, baseline: AudioSignal.silenceLevel, spread: 0, cutoff: 0, segments: [], notAssessedReason: "the track is silent")
        }

        let baseline = median(levels)
        let spread = 1.4826 * median(levels.map { abs($0 - baseline) })
        let cutoff = max(threshold, 3 * spread)

        // Runs of consecutive windows off the baseline in the same direction.
        var runs: [ClosedRange<Int>] = []
        var runStart: Int?
        var runSign = 0
        for (index, level) in levels.enumerated() {
            let difference = level - baseline
            let sign = abs(difference) >= cutoff ? (difference > 0 ? 1 : -1) : 0
            if sign != 0, sign == runSign, runStart != nil {
                continue
            }
            if let start = runStart {
                runs.append(start...(index - 1))
                runStart = nil
            }
            if sign != 0 {
                runStart = index
            }
            runSign = sign
        }
        if let start = runStart {
            runs.append(start...(levels.count - 1))
        }

        let mismatched = runs.reduce(0) { $0 + $1.count }
        guard mismatched * 2 < levels.count else {
            return NoiseFloorResult(levels: levels, baseline: baseline, spread: spread, cutoff: cutoff, segments: [], notAssessedReason: nil)
        }
        let segments = runs.filter { $0.count >= minimumRunWindows }.map { run -> NoiseFloorSegment in
            let level = median(run.map { levels[$0] })
            let excess = abs(level - baseline) - cutoff
            return NoiseFloorSegment(
                start: Double(run.lowerBound) * windowDuration,
                end: Double(run.upperBound + 1) * windowDuration,
                level: level,
                baseline: baseline,
                weight: min(70, 30 + 4 * max(0, excess))
            )
        }
        return NoiseFloorResult(levels: levels, baseline: baseline, spread: spread, cutoff: cutoff, segments: segments, notAssessedReason: nil)
    }

    static func median(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        let middle = sorted.count / 2
        return sorted.count % 2 == 1 ? sorted[middle] : (sorted[middle - 1] + sorted[middle]) / 2
    }
}
