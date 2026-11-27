/// A contiguous run of sampled frames whose sensor noise doesn't match the
/// rest of the video's.
public struct CrossFramePRNUSegment: Sendable, Equatable, Codable {
    /// First and last sampled frame of the run (indices into the samples).
    public let firstSample: Int
    public let lastSample: Int
    /// Mean noise correlation between pairs of frames outside the run.
    public let restCorrelation: Double
    /// Mean noise correlation between frames inside the run and frames outside it.
    public let crossCorrelation: Double
    /// Mean noise correlation between pairs of frames inside the run, if it
    /// has at least two.
    public let segmentCorrelation: Double?
    /// 50 to 100: how far below the rest's own agreement the cross
    /// correlation falls (100 when it's zero or negative).
    public let score: Double

    public var sampleCount: Int {
        lastSample - firstSample + 1
    }
}

/// What `CrossFramePRNUConsistency.analyze` concluded.
public struct CrossFramePRNUResult: Sendable, Equatable {
    /// The most inconsistent run of frames, if any clears the thresholds.
    public let segment: CrossFramePRNUSegment?
    /// Mean correlation over every pair of frames.
    public let meanCorrelation: Double?
    /// How many frames took part.
    public let frameCount: Int
    /// Why consistency couldn't be judged, if it couldn't.
    public let notAssessedReason: String?
}

/// Whether the sensor noise of a video's sampled frames tells one story.
///
/// Every frame a camera records carries the same faint sensor fingerprint
/// (PRNU), so the noise residuals of frames from one recording correlate
/// with each other. A segment recorded with a different camera -- or
/// generated, or re-rendered -- doesn't share that fingerprint: its frames
/// correlate with each other (if at all) but not with the rest.
///
/// This takes the pairwise correlations of the frames' residuals and looks
/// for the contiguous run of frames that agrees least with everything
/// else. For each candidate run of `minimumSegmentFrames` up to half the
/// frames (leaving at least two outside it), it compares the mean
/// correlation between the frames outside the run with the mean between
/// the run and the outside. A run is reported when the outside frames agree
/// with each other at least `minimumRestCorrelation` (there is a
/// fingerprint to compare against) and the run agrees with them less than
/// `separationRatio` times as well. The run with the widest gap wins.
///
/// The test is relative, so it adapts to how strong the fingerprint is in a
/// given video; heavy compression weakens every correlation alike. It's
/// independent of how the correlations were computed, which keeps it
/// testable on synthetic matrices.
public enum CrossFramePRNUConsistency {
    /// Frames needed to judge consistency at all.
    public static let minimumFrames = 4
    /// The shortest run reported, in sampled frames. A single odd frame (one
    /// very dark or blurred frame, say) isn't enough to call a segment.
    public static let minimumSegmentFrames = 2
    /// The least mean correlation between the other frames for there to be
    /// a fingerprint to compare a run against.
    public static let minimumRestCorrelation = 0.02
    /// A run is inconsistent when it correlates with the rest less than
    /// this fraction of how well the rest correlate with each other.
    public static let separationRatio = 0.5

    /// - Parameter correlations: A symmetric matrix of pairwise
    ///   correlations, `nil` where a pair couldn't be compared. The diagonal
    ///   is ignored.
    public static func analyze(correlations: [[Double?]]) -> CrossFramePRNUResult {
        let count = correlations.count
        let sums = BlockSums(correlations)
        let overall = sums.mean(rows: 0..<count, columns: 0..<count)
        guard count >= minimumFrames else {
            return CrossFramePRNUResult(segment: nil, meanCorrelation: overall, frameCount: count,
                                        notAssessedReason: "fewer than \(minimumFrames) frames had measurable sensor noise")
        }

        var best: CrossFramePRNUSegment?
        let longest = count / 2
        if longest >= minimumSegmentFrames {
            for length in minimumSegmentFrames...longest {
                for start in 0...(count - length) {
                    let end = start + length // exclusive
                    guard count - length >= 2, let segment = evaluate(sums, count: count, start: start, end: end) else { continue }
                    if let current = best, current.restCorrelation - current.crossCorrelation >= segment.restCorrelation - segment.crossCorrelation {
                        continue
                    }
                    best = segment
                }
            }
        }

        if best == nil, (overall ?? 0) < minimumRestCorrelation {
            let measured = overall.map(format4) ?? "none"
            return CrossFramePRNUResult(segment: nil, meanCorrelation: overall, frameCount: count,
                                        notAssessedReason: "the sensor noise is too weak to compare between frames (mean correlation \(measured))")
        }
        return CrossFramePRNUResult(segment: best, meanCorrelation: overall, frameCount: count, notAssessedReason: nil)
    }

    /// The run `start..<end` as a segment, if it clears both thresholds.
    static func evaluate(_ sums: BlockSums, count: Int, start: Int, end: Int) -> CrossFramePRNUSegment? {
        let before = 0..<start
        let inside = start..<end
        let after = end..<count
        // Pairs within the rest: before x before, after x after, and before x after (both ways).
        let rest = sums.combined([(before, before), (after, after), (before, after), (after, before)])
        let cross = sums.combined([(inside, before), (inside, after)])
        guard let restCorrelation = rest, let crossCorrelation = cross, restCorrelation >= minimumRestCorrelation,
              crossCorrelation < separationRatio * restCorrelation else { return nil }
        let score = 50 + 50 * min(1, max(0, 1 - crossCorrelation / restCorrelation))
        return CrossFramePRNUSegment(firstSample: start, lastSample: end - 1, restCorrelation: restCorrelation, crossCorrelation: crossCorrelation,
                                     segmentCorrelation: sums.mean(rows: inside, columns: inside), score: score)
    }

    static func format4(_ value: Double) -> String {
        let scaled = (value * 10_000).rounded() / 10_000
        return "\(scaled)"
    }

    /// Prefix sums of a correlation matrix (values and how many are
    /// present), so the mean over any block is O(1).
    struct BlockSums {
        private let values: [[Double]]
        private let counts: [[Int]]

        init(_ matrix: [[Double?]]) {
            let size = matrix.count
            var values = [[Double]](repeating: [Double](repeating: 0, count: size + 1), count: size + 1)
            var counts = [[Int]](repeating: [Int](repeating: 0, count: size + 1), count: size + 1)
            for row in 0..<size {
                for column in 0..<size {
                    let entry = row != column && matrix[row].indices.contains(column) ? matrix[row][column] : nil
                    let value = entry.flatMap { $0.isFinite ? $0 : nil }
                    values[row + 1][column + 1] = values[row][column + 1] + values[row + 1][column] - values[row][column] + (value ?? 0)
                    counts[row + 1][column + 1] = counts[row][column + 1] + counts[row + 1][column] - counts[row][column] + (value == nil ? 0 : 1)
                }
            }
            self.values = values
            self.counts = counts
        }

        func sum(rows: Range<Int>, columns: Range<Int>) -> (value: Double, count: Int) {
            guard !rows.isEmpty, !columns.isEmpty else { return (0, 0) }
            let (r0, r1, c0, c1) = (rows.lowerBound, rows.upperBound, columns.lowerBound, columns.upperBound)
            let value = values[r1][c1] - values[r0][c1] - values[r1][c0] + values[r0][c0]
            let count = counts[r1][c1] - counts[r0][c1] - counts[r1][c0] + counts[r0][c0]
            return (value, count)
        }

        func mean(rows: Range<Int>, columns: Range<Int>) -> Double? {
            combined([(rows, columns)])
        }

        func combined(_ blocks: [(Range<Int>, Range<Int>)]) -> Double? {
            var total = 0.0
            var count = 0
            for (rows, columns) in blocks {
                let block = sum(rows: rows, columns: columns)
                total += block.value
                count += block.count
            }
            return count > 0 ? total / Double(count) : nil
        }
    }
}
