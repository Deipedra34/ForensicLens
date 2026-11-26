import Foundation
import ForensicLens

/// One irregularity in a video's encoding structure.
public struct GOPAnomaly: Sendable, Equatable, Codable {
    public enum Kind: String, Sendable, Codable {
        /// A keyframe sooner than the stream's regular spacing.
        case earlyKeyframe
        /// More frames than the regular spacing between two keyframes.
        case lateKeyframe
        /// Several keyframe intervals in a row off the regular spacing.
        case keyframeCadenceChange
        /// More time between two consecutive frames than the frame rate allows.
        case timestampGap
        /// A frame with the same timestamp as the one before it.
        case duplicateTimestamp
        /// Decode timestamps that go backwards.
        case timestampRegression
        /// A stretch of groups of pictures predicted differently (with or
        /// without B-frames) from the rest of the video.
        case predictionChange
        /// Packets the demuxer flagged as corrupt.
        case corruptPackets
    }

    public let kind: Kind
    /// A plain-language sentence for the report.
    public let message: String
    /// How suspicious this alone is, 0 to 100.
    public let weight: Double
    /// Where in the video it is.
    public let timeRange: TimeRange

    public init(kind: Kind, message: String, weight: Double, timeRange: TimeRange) {
        self.kind = kind
        self.message = message
        self.weight = weight
        self.timeRange = timeRange
    }
}

/// The shape of a video's encoding structure, as recorded in reports.
public struct GOPSummary: Sendable, Equatable, Codable {
    public let packetCount: Int
    public let keyframeCount: Int
    /// The keyframe spacing (in frames) most intervals share, if one clearly
    /// dominates; `nil` when keyframes are placed adaptively.
    public let regularKeyframeInterval: Int?
    /// The fraction of keyframe intervals with exactly that spacing.
    public let regularIntervalShare: Double?
    public let shortestKeyframeInterval: Int?
    public let longestKeyframeInterval: Int?
    /// Whether any group of pictures stores frames out of display order (B-frames).
    public let usesFrameReordering: Bool
    /// The usual time between frames, in seconds.
    public let frameDuration: Double
    /// Whether every frame is a keyframe by design (Motion JPEG, ProRes, ...).
    public let intraOnly: Bool
}

/// The result of `GOPAnomalyDetector.analyze`.
public struct GOPAnalysis: Sendable, Equatable {
    public let summary: GOPSummary
    public let anomalies: [GOPAnomaly]
    /// Why the structure couldn't be judged at all, if it couldn't.
    public let notAssessedReason: String?
    /// Which checks were left out for this stream, and why.
    public let skippedChecks: [String]
}

/// Looks for the marks editing leaves in a video's encoding structure.
///
/// A camera or a single encoding pass usually produces a very regular
/// stream: keyframes at a fixed spacing (often every 1 or 2 seconds),
/// timestamps one frame interval apart, and the same prediction structure
/// (with or without B-frames) throughout. Cutting frames out, inserting a
/// segment, or splicing in material encoded separately tends to break that
/// regularity at the edit:
///
/// - **Keyframe placement.** When one keyframe spacing accounts for at least
///   `dominanceThreshold` of all intervals, intervals that differ from it
///   are reported: a keyframe that comes early (something inserted, or an
///   encoder restarted mid-stream), one that comes late, or a run of them (a
///   segment encoded with different settings). Encoders that place keyframes
///   adaptively at scene changes don't have a dominant spacing, and this
///   check stands down for them rather than flag every scene cut.
/// - **Timestamps.** A jump of more than `gapFactor` frame intervals (frames
///   missing), two frames with one timestamp, and decode timestamps running
///   backwards (two recordings joined without re-timing).
/// - **Prediction structure.** A stretch of groups of pictures that uses
///   B-frames when the rest doesn't, or the other way around.
/// - **Corrupt packets**, as flagged by the demuxer.
///
/// Nothing here decodes a frame; it reads only packet timestamps, sizes,
/// and keyframe flags, so it's fast on any length of video. Each irregularity
/// is evidence, not proof: dropped frames during capture, variable frame
/// rate recording, and some phones' keyframe-on-demand behavior can cause
/// some of them too, which is why each carries a moderate weight.
public enum GOPAnomalyDetector {
    /// The share of keyframe intervals one spacing needs before others count
    /// as irregular.
    public static let dominanceThreshold = 0.7
    /// A gap between consecutive frames longer than this many frame
    /// intervals counts as missing time.
    public static let gapFactor = 2.5
    /// Keyframe intervals needed before keyframe spacing is judged.
    public static let minimumKeyframeIntervals = 3
    /// Groups of pictures shorter than this aren't used to judge the
    /// prediction structure (a short trailing GOP may legitimately lack
    /// B-frames).
    public static let minimumGOPLengthForPrediction = 4
    /// At most this many anomalies of each kind are listed individually.
    public static let maximumAnomaliesPerKind = 5

    public static func analyze(_ timeline: PacketTimeline, intraOnly: Bool) -> GOPAnalysis {
        let packets = timeline.packets
        let keyframes = packets.indices.filter { packets[$0].isKeyframe }
        let intervals = zip(keyframes.dropFirst(), keyframes).map { $0 - $1 }
        let regular = dominantInterval(intervals)
        let reordering = gopReordering(packets, keyframes: keyframes)

        let summary = GOPSummary(
            packetCount: packets.count,
            keyframeCount: keyframes.count,
            regularKeyframeInterval: regular?.interval,
            regularIntervalShare: regular?.share,
            shortestKeyframeInterval: intervals.min(),
            longestKeyframeInterval: intervals.max(),
            usesFrameReordering: reordering.contains { $0.reorders },
            frameDuration: timeline.frameDuration,
            intraOnly: intraOnly
        )
        guard packets.count >= 2 else {
            return GOPAnalysis(summary: summary, anomalies: [], notAssessedReason: "the stream has fewer than 2 frames", skippedChecks: [])
        }

        var anomalies: [GOPAnomaly] = []
        var skipped: [String] = []
        if intraOnly {
            skipped.append("keyframe placement and prediction structure (every frame of this codec is a keyframe)")
        } else if keyframes.count == packets.count {
            skipped.append("keyframe placement and prediction structure (every frame is a keyframe)")
        } else {
            if intervals.count < minimumKeyframeIntervals {
                skipped.append("keyframe placement (too few keyframes to establish a pattern)")
            } else if let regular, regular.share >= dominanceThreshold, regular.interval >= 2 {
                anomalies += keyframeAnomalies(timeline, keyframes: keyframes, intervals: intervals, regular: regular.interval)
            } else {
                skipped.append("keyframe placement (keyframes are placed adaptively, with no regular spacing)")
            }
            anomalies += predictionAnomalies(timeline, groups: reordering)
        }
        anomalies += timestampAnomalies(timeline)
        anomalies += corruptionAnomalies(timeline)
        return GOPAnalysis(summary: summary, anomalies: anomalies, notAssessedReason: nil, skippedChecks: skipped)
    }

    /// The combined score of `anomalies`, 0 to 95: 1 - prod(1 - weight).
    /// Several independent irregularities add up, but the encoding structure
    /// alone never reaches certainty.
    public static func score(_ anomalies: [GOPAnomaly]) -> Double {
        let clean = anomalies.reduce(1.0) { $0 * (1 - min(max($1.weight, 0), 100) / 100) }
        return min(95, (1 - clean) * 100)
    }

    // MARK: - Keyframes

    /// The most common interval and its share, ties going to the shorter one.
    static func dominantInterval(_ intervals: [Int]) -> (interval: Int, share: Double)? {
        guard !intervals.isEmpty else { return nil }
        var counts: [Int: Int] = [:]
        for interval in intervals { counts[interval, default: 0] += 1 }
        guard let best = counts.max(by: { $0.value != $1.value ? $0.value < $1.value : $0.key > $1.key }) else { return nil }
        return (best.key, Double(best.value) / Double(intervals.count))
    }

    static func keyframeAnomalies(_ timeline: PacketTimeline, keyframes: [Int], intervals: [Int], regular: Int) -> [GOPAnomaly] {
        // Runs of consecutive intervals that differ from the regular one.
        var runs: [ClosedRange<Int>] = []
        var start: Int?
        for (index, interval) in intervals.enumerated() {
            if interval != regular {
                if start == nil { start = index }
            } else if let open = start {
                runs.append(open...(index - 1))
                start = nil
            }
        }
        if let open = start { runs.append(open...(intervals.count - 1)) }

        let seconds = TimeRangeDescriber.timestamp(Double(regular) * timeline.frameDuration)
        return runs.map { run -> GOPAnomaly in
            let firstKeyframe = timeline.frameNumbers[keyframes[run.lowerBound]]
            let lastKeyframe = timeline.frameNumbers[keyframes[run.upperBound + 1]]
            if run.count == 1 {
                let interval = intervals[run.lowerBound]
                if interval < regular {
                    return GOPAnomaly(
                        kind: .earlyKeyframe,
                        message: "A keyframe at frame \(lastKeyframe) (\(TimeRangeDescriber.timestamp(timeline.times[lastKeyframe]))) comes only \(interval) frames after the previous one; the rest of the video has one every \(regular) frames (\(seconds)). Inserting material or restarting the encoder mid-stream leaves this mark.",
                        weight: 45,
                        timeRange: timeline.range(ofFrame: lastKeyframe)
                    )
                }
                return GOPAnomaly(
                    kind: .lateKeyframe,
                    message: "\(interval) frames pass between the keyframes at frames \(firstKeyframe) and \(lastKeyframe), where the rest of the video has one every \(regular) frames (\(seconds)).",
                    weight: 35,
                    timeRange: timeline.range(fromFrame: firstKeyframe, toFrame: max(firstKeyframe, lastKeyframe - 1))
                )
            }
            let spacings = run.map { intervals[$0] }
            let low = spacings.min() ?? regular
            let high = spacings.max() ?? regular
            let spacing = low == high ? "every \(low) frames" : "every \(low)-\(high) frames"
            return GOPAnomaly(
                kind: .keyframeCadenceChange,
                message: "From frame \(firstKeyframe) to frame \(lastKeyframe), keyframes come \(spacing) instead of every \(regular): this stretch looks encoded with different settings from the rest of the video.",
                weight: 50,
                timeRange: timeline.range(fromFrame: firstKeyframe, toFrame: max(firstKeyframe, lastKeyframe - 1))
            )
        }
    }

    // MARK: - Prediction structure

    struct GroupOfPictures: Equatable {
        /// Decode indices of the group's first and last packets.
        let first: Int
        let last: Int
        let reorders: Bool

        var length: Int { last - first + 1 }
    }

    /// Each group of pictures and whether it stores frames out of display
    /// order: a packet whose presentation time is earlier than one decoded
    /// before it in the same group.
    static func gopReordering(_ packets: [PacketRecord], keyframes: [Int]) -> [GroupOfPictures] {
        guard !keyframes.isEmpty else { return [] }
        var groups: [GroupOfPictures] = []
        let bounds = keyframes + [packets.count]
        for (start, end) in zip(bounds, bounds.dropFirst()) where end > start {
            var latest = -Double.infinity
            var reorders = false
            for packet in packets[start..<end] {
                guard let pts = packet.pts else { continue }
                if pts < latest { reorders = true }
                latest = max(latest, pts)
            }
            groups.append(GroupOfPictures(first: start, last: end - 1, reorders: reorders))
        }
        return groups
    }

    static func predictionAnomalies(_ timeline: PacketTimeline, groups: [GroupOfPictures]) -> [GOPAnomaly] {
        let eligible = groups.filter { $0.length >= minimumGOPLengthForPrediction }
        guard eligible.count >= 4 else { return [] }
        let reordering = eligible.filter(\.reorders).count
        let majority = reordering * 2 >= eligible.count
        let minority = eligible.count - (majority ? reordering : eligible.count - reordering)
        // Only a minority clearly smaller than the rest stands out.
        guard minority > 0, Double(minority) <= Double(eligible.count) / 3 else { return [] }

        var runs: [[GroupOfPictures]] = []
        var previousWasMinority = false
        for group in eligible {
            let isMinority = group.reorders != majority
            if isMinority {
                if previousWasMinority {
                    runs[runs.count - 1].append(group)
                } else {
                    runs.append([group])
                }
            }
            previousWasMinority = isMinority
        }
        return runs.compactMap { run -> GOPAnomaly? in
            guard let first = run.first, let last = run.last else { return nil }
            let firstFrame = timeline.frameNumbers[first.first]
            let lastFrame = (first.first...last.last).map { timeline.frameNumbers[$0] }.max() ?? firstFrame
            let range = timeline.range(fromFrame: firstFrame, toFrame: lastFrame)
            let structure = majority ? "without the B-frames the rest of the video uses" : "with B-frames the rest of the video doesn't use"
            return GOPAnomaly(
                kind: .predictionChange,
                message: "From frame \(firstFrame) to frame \(lastFrame) (\(TimeRangeDescriber.describe(range))), frames are encoded \(structure): a sign this stretch went through a different encoder or settings.",
                weight: 45,
                timeRange: range
            )
        }
    }

    // MARK: - Timestamps

    static func timestampAnomalies(_ timeline: PacketTimeline) -> [GOPAnomaly] {
        var gaps: [GOPAnomaly] = []
        var duplicates: [GOPAnomaly] = []
        let expected = timeline.frameDuration
        for frame in timeline.times.indices.dropFirst() where timeline.hasTimestamp[frame] && timeline.hasTimestamp[frame - 1] {
            let delta = timeline.times[frame] - timeline.times[frame - 1]
            if delta > gapFactor * expected, delta - expected > 0.02 {
                let range = TimeRange(start: timeline.times[frame - 1], end: timeline.times[frame], firstFrame: frame - 1, lastFrame: frame)
                gaps.append(GOPAnomaly(
                    kind: .timestampGap,
                    message: "About \(TimeRangeDescriber.timestamp(delta - expected)) of time is missing between frames \(frame - 1) and \(frame) (\(TimeRangeDescriber.timestamp(timeline.times[frame - 1])) to \(TimeRangeDescriber.timestamp(timeline.times[frame]))), where frames are otherwise \(TimeRangeDescriber.timestamp(expected)) apart: frames may have been cut out here (or dropped during recording).",
                    weight: 40,
                    timeRange: range
                ))
            } else if delta == 0 {
                duplicates.append(GOPAnomaly(
                    kind: .duplicateTimestamp,
                    message: "Frame \(frame) has the same timestamp as frame \(frame - 1) (\(TimeRangeDescriber.timestamp(timeline.times[frame]))).",
                    weight: 25,
                    timeRange: timeline.range(ofFrame: frame)
                ))
            }
        }

        var regressions: [GOPAnomaly] = []
        var previousDTS: Double?
        for (index, packet) in timeline.packets.enumerated() {
            guard let dts = packet.dts else { continue }
            if let previous = previousDTS, dts < previous {
                let frame = timeline.frameNumbers[index]
                regressions.append(GOPAnomaly(
                    kind: .timestampRegression,
                    message: "Decode timestamps jump backwards at packet \(index) (from \(String(format: "%.3f", previous)) s to \(String(format: "%.3f", dts)) s): typical of two recordings joined without re-timing.",
                    weight: 50,
                    timeRange: timeline.range(ofFrame: frame)
                ))
            }
            previousDTS = dts
        }
        return capped(gaps) + capped(duplicates) + capped(regressions)
    }

    static func corruptionAnomalies(_ timeline: PacketTimeline) -> [GOPAnomaly] {
        let corrupt = timeline.packets.indices.filter { timeline.packets[$0].isCorrupt }
        guard let first = corrupt.first else { return [] }
        let frame = timeline.frameNumbers[first]
        return [GOPAnomaly(
            kind: .corruptPackets,
            message: "\(corrupt.count) packet\(corrupt.count == 1 ? " is" : "s are") flagged as corrupt by the demuxer, the first at frame \(frame) (\(TimeRangeDescriber.timestamp(timeline.times[frame]))): damage, or a careless edit.",
            weight: 20,
            timeRange: timeline.range(ofFrame: frame)
        )]
    }

    /// The first `maximumAnomaliesPerKind` of `anomalies`; the rest are
    /// folded into the last one listed, so a badly broken stream doesn't
    /// produce hundreds of lines (or hundreds of times the evidence).
    static func capped(_ anomalies: [GOPAnomaly]) -> [GOPAnomaly] {
        guard anomalies.count > maximumAnomaliesPerKind else { return anomalies }
        var kept = Array(anomalies.prefix(maximumAnomaliesPerKind))
        let extra = anomalies.count - maximumAnomaliesPerKind
        let last = kept[kept.count - 1]
        kept[kept.count - 1] = GOPAnomaly(kind: last.kind, message: last.message + " (\(extra) more like this are not listed.)", weight: last.weight, timeRange: last.timeRange)
        return kept
    }
}
