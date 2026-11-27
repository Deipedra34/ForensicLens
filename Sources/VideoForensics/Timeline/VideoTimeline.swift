import ForensicLens

/// Where in a video the checks found something, across all of them: the
/// view a video report leads with.
public struct VideoTimeline: Sendable, Equatable, Codable {
    /// A stretch of video one or more checks flagged. Stretches flagged by
    /// different checks that overlap are merged into one segment.
    public struct Segment: Sendable, Equatable, Codable {
        public let timeRange: TimeRange
        /// The checks that flagged some part of this stretch, sorted.
        public let analyzerIDs: [String]
        /// The highest weight among the observations here.
        public let peakScore: Double
        /// What each check observed here, prefixed with its identifier.
        public let observations: [String]
    }

    /// One sampled frame: when it is, its image-check suspicion score, and
    /// which checks flagged it.
    public struct Sample: Sendable, Equatable, Codable {
        public let sample: Int
        public let frameNumber: Int
        public let time: Double
        public let overallScore: Double
        public let flaggedAnalyzers: [String]
    }

    /// How long the video is, in seconds.
    public let duration: Double
    /// The flagged stretches, in order.
    public let segments: [Segment]
    /// Every sampled frame, in order.
    public let samples: [Sample]

    public init(duration: Double, segments: [Segment], samples: [Sample]) {
        self.duration = duration
        self.segments = segments
        self.samples = samples
    }

    /// The timeline of `findings` (the video-level findings, image checks
    /// and inter-frame checks alike) and of the sampled `frames`.
    public static func build(findings: [AnalyzerFinding], frames: [FrameAnalysis], duration: Double) -> VideoTimeline {
        struct Observation {
            let range: TimeRange
            let analyzerID: String
            let weight: Double
            let message: String
        }
        var observations: [Observation] = []
        for finding in findings where DetectorStatus.classify(finding) == .flagged {
            for indicator in finding.indicators {
                for range in indicator.timeRanges {
                    observations.append(Observation(range: range, analyzerID: finding.analyzerID, weight: indicator.weight, message: indicator.message))
                }
            }
        }
        observations.sort { (lhs: Observation, rhs: Observation) -> Bool in
            if lhs.range.start != rhs.range.start {
                return lhs.range.start < rhs.range.start
            }
            return lhs.range.end < rhs.range.end
        }

        var groups: [[Observation]] = []
        var groupEnd = -Double.infinity
        for observation in observations {
            // Overlapping (not merely touching) stretches share a segment; a
            // zero-length one joins the stretch it falls inside.
            let overlaps = observation.range.start < groupEnd
            let insidePoint = observation.range.duration == 0 && observation.range.start <= groupEnd
            if !groups.isEmpty, overlaps || insidePoint {
                groups[groups.count - 1].append(observation)
                groupEnd = max(groupEnd, observation.range.end)
            } else {
                groups.append([observation])
                groupEnd = observation.range.end
            }
        }

        let segments = groups.compactMap { group -> Segment? in
            guard let range = TimeRange.spanning(group.map(\.range)) else { return nil }
            return Segment(
                timeRange: range,
                analyzerIDs: Array(Set(group.map(\.analyzerID))).sorted(),
                peakScore: group.map(\.weight).max() ?? 0,
                observations: group.map { "[\($0.analyzerID)] \($0.message)" }
            )
        }
        let samples = frames.map { frame in
            Sample(sample: frame.sample, frameNumber: frame.frameNumber, time: frame.time, overallScore: frame.overallScore,
                   flaggedAnalyzers: frame.findings.filter { DetectorStatus.classify($0) == .flagged }.map(\.analyzerID))
        }
        return VideoTimeline(duration: duration, segments: segments, samples: samples)
    }
}
