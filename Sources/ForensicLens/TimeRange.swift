/// A stretch of a video, in seconds from its start, optionally with the
/// frame numbers it covers.
///
/// The temporal counterpart of `Region`: where a region says *where* in an
/// image an indicator was observed, a time range says *when* in a video. An
/// image analyzer never produces one; video analysis attaches them to the
/// findings it builds across frames, and confidence calibration and the
/// narrative read them the same way they read regions.
public struct TimeRange: Sendable, Hashable, Codable {
    /// Start, in seconds.
    public let start: Double
    /// End, in seconds; never before `start`.
    public let end: Double
    /// First and last frame number covered, if known (0-based, in
    /// presentation order).
    public let firstFrame: Int?
    public let lastFrame: Int?

    public init(start: Double, end: Double, firstFrame: Int? = nil, lastFrame: Int? = nil) {
        let safeStart = start.isFinite ? max(0, start) : 0
        let safeEnd = end.isFinite ? end : safeStart
        self.start = safeStart
        self.end = max(safeStart, safeEnd)
        self.firstFrame = firstFrame
        self.lastFrame = lastFrame.map { last in firstFrame.map { max($0, last) } ?? last }
    }

    public var duration: Double {
        end - start
    }

    /// The overlap between this range and `other`, or `nil` if they don't
    /// overlap for any length of time. It keeps frame numbers when both
    /// ranges have them (the frames they share); otherwise it has none.
    public func intersection(_ other: TimeRange) -> TimeRange? {
        let lower = max(start, other.start)
        let upper = min(end, other.end)
        guard upper > lower else { return nil }
        if let first = firstFrame, let last = lastFrame, let otherFirst = other.firstFrame, let otherLast = other.lastFrame {
            return TimeRange(start: lower, end: upper, firstFrame: max(first, otherFirst), lastFrame: min(last, otherLast))
        }
        return TimeRange(start: lower, end: upper)
    }

    /// The smallest range containing every range in `ranges`, or `nil` for none.
    public static func spanning(_ ranges: [TimeRange]) -> TimeRange? {
        guard let start = ranges.map(\.start).min(), let end = ranges.map(\.end).max() else { return nil }
        let first = ranges.compactMap(\.firstFrame).min()
        let last = ranges.compactMap(\.lastFrame).max()
        return TimeRange(start: start, end: end, firstFrame: first, lastFrame: last)
    }
}
