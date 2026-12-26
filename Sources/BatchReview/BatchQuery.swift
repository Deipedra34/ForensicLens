import Foundation
import JobQueue

/// Which of a batch's files to show, and in what order.
public struct BatchQuery: Sendable, Equatable {
    public enum SortKey: String, Sendable, CaseIterable {
        case score
        case name
        case status
    }

    public enum Order: String, Sendable, CaseIterable {
        case ascending = "asc"
        case descending = "desc"
    }

    /// Most suspicious first by default.
    public var sort: SortKey = .score
    public var order: Order = .descending
    /// Only files of this kind.
    public var kind: BatchFileKind?
    /// Only files scoring at least, or at most, this much. Either one leaves
    /// out files without a score.
    public var minimumScore: Double?
    public var maximumScore: Double?
    /// Only files this detector flagged.
    public var detector: String?

    public init() {}

    /// The files of `batch` that match, sorted.
    public func apply(to batch: ReviewBatch) -> [BatchFile] {
        batch.files.filter(matches).sorted(by: precedes)
    }

    func matches(_ file: BatchFile) -> Bool {
        if let kind, file.kind != kind { return false }
        if minimumScore != nil || maximumScore != nil {
            guard let score = file.summary?.score else { return false }
            if let minimumScore, score < minimumScore { return false }
            if let maximumScore, score > maximumScore { return false }
        }
        if let detector {
            guard let summary = file.summary, summary.fired.contains(where: { $0.id == detector }) else { return false }
        }
        return true
    }

    /// Files that tie are ordered by name, then by when they were added, so
    /// the order never changes between two identical requests.
    private func precedes(_ left: BatchFile, _ right: BatchFile) -> Bool {
        switch sort {
        case .score:
            // A file without a score goes last whichever way scores run: it
            // isn't more or less suspicious, just not known.
            switch (left.summary?.score, right.summary?.score) {
            case (nil, _?): return false
            case (_?, nil): return true
            case (let a?, let b?) where a != b: return order == .ascending ? a < b : a > b
            default: break
            }
        case .status:
            let (a, b) = (Self.rank(left.status), Self.rank(right.status))
            if a != b { return order == .ascending ? a < b : a > b }
        case .name:
            switch Self.compareNames(left, right) {
            case .orderedAscending: return order == .ascending
            case .orderedDescending: return order == .descending
            case .orderedSame: break
            }
        }
        switch Self.compareNames(left, right) {
        case .orderedAscending: return true
        case .orderedDescending: return false
        case .orderedSame: return (left.submittedAt, left.id.uuidString) < (right.submittedAt, right.id.uuidString)
        }
    }

    /// Ignores case, and puts "photo 2" before "photo 10".
    private static func compareNames(_ left: BatchFile, _ right: BatchFile) -> ComparisonResult {
        left.name.compare(right.name, options: [.caseInsensitive, .numeric])
    }

    private static func rank(_ status: JobStatus) -> Int {
        switch status {
        case .queued: return 0
        case .running: return 1
        case .complete: return 2
        case .failed: return 3
        }
    }
}
