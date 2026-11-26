import ForensicLens

/// Which frames of a video get decoded and run through the image analyzers.
///
/// Running every image check on every frame of even a short clip would take
/// far too long (see README.md, "Video Forensics", for timings), so video
/// analysis samples: every Nth frame, or one frame every K seconds, capped
/// at a maximum number of frames spread evenly over the whole video. Each
/// sampled frame then stands for the stretch of video up to the next one.
///
/// Frame numbers here are in presentation (display) order, counted from 0,
/// which is the order FFmpeg's decoder hands frames out and the numbering
/// its `select` filter uses. Times are seconds from the first frame.
public struct FrameSamplingPlan: Sendable, Equatable, Codable {
    /// The sampled frame numbers, ascending.
    public let frameNumbers: [Int]
    /// The time of each sampled frame, in seconds from the first frame.
    public let frameTimes: [Double]
    /// How many frames the video has.
    public let totalFrames: Int
    /// When the last frame ends, in seconds from the first frame.
    public let duration: Double
    /// The rule that picked the frames, for reports: "every 2 s",
    /// "every 30th frame", plus any cap that thinned them out.
    public let rule: String

    /// The plan for a video whose frames (in presentation order) are at
    /// `times`, sampling every `everyFrames` frames if that's positive, and
    /// otherwise one frame every `everySeconds` seconds; then, if that gives
    /// more than `maximumFrames` (when positive), that many spread evenly
    /// over all of them. The first frame is always sampled.
    ///
    /// - Parameter times: Frame times in seconds, in presentation order. They
    ///   are measured from the first entry, so a stream that starts at a
    ///   non-zero timestamp still starts at 0 here.
    public init(times: [Double], everyFrames: Int, everySeconds: Double, maximumFrames: Int) {
        let origin = times.first ?? 0
        let relative = times.map { max(0, $0 - origin) }
        let count = relative.count

        var candidates: [Int] = []
        var rule: String
        if everyFrames > 0 {
            candidates = Array(stride(from: 0, to: count, by: everyFrames))
            rule = everyFrames == 1 ? "every frame" : "every \(Self.ordinal(everyFrames)) frame"
        } else if everySeconds > 0 {
            // The first frame at or after each multiple of `everySeconds`;
            // a gap longer than the step skips the multiples inside it.
            var target = 0.0
            let tolerance = 1e-6
            for (frame, time) in relative.enumerated() where time + tolerance >= target {
                candidates.append(frame)
                while target <= time + tolerance { target += everySeconds }
            }
            rule = "every \(TimeRangeDescriber.timestamp(everySeconds))"
        } else {
            candidates = Array(0..<count)
            rule = "every frame"
        }

        if maximumFrames > 0, candidates.count > maximumFrames {
            let available = candidates.count
            let picked = maximumFrames == 1 ? [0] : (0..<maximumFrames).map { $0 * (available - 1) / (maximumFrames - 1) }
            var seen = Set<Int>()
            candidates = picked.compactMap { seen.insert($0).inserted ? candidates[$0] : nil }
            rule += ", capped at \(maximumFrames) frames spread over the whole video"
        }

        self.frameNumbers = candidates
        self.frameTimes = candidates.map { relative[$0] }
        self.totalFrames = count
        self.duration = (relative.last ?? 0) + Self.typicalFrameDuration(relative)
        self.rule = rule
    }

    /// The stretch of video sampled frame `sample` (an index into
    /// `frameNumbers`) stands for: from its own time to the next sampled
    /// frame's (or the end of the video), covering its own frame number up
    /// to the frame before the next sample.
    public func representedRange(ofSample sample: Int) -> TimeRange? {
        guard frameNumbers.indices.contains(sample) else { return nil }
        let isLast = sample == frameNumbers.count - 1
        let end = isLast ? duration : frameTimes[sample + 1]
        let lastFrame = isLast ? max(frameNumbers[sample], totalFrames - 1) : frameNumbers[sample + 1] - 1
        return TimeRange(start: frameTimes[sample], end: end, firstFrame: frameNumbers[sample], lastFrame: lastFrame)
    }

    /// The median gap between consecutive frames, or 0 for a single frame.
    static func typicalFrameDuration(_ times: [Double]) -> Double {
        guard times.count > 1 else { return 0 }
        let gaps = zip(times.dropFirst(), times).map { $0 - $1 }.filter { $0 > 0 }.sorted()
        guard !gaps.isEmpty else { return 0 }
        return gaps[gaps.count / 2]
    }

    static func ordinal(_ number: Int) -> String {
        let suffix: String
        switch (number % 10, number % 100) {
        case (_, 11...13): suffix = "th"
        case (1, _): suffix = "st"
        case (2, _): suffix = "nd"
        case (3, _): suffix = "rd"
        default: suffix = "th"
        }
        return "\(number)\(suffix)"
    }
}
