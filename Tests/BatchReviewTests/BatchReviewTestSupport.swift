import Foundation
import ForensicLens
@testable import BatchReview

/// A fixed point in time, `seconds` later.
func at(_ seconds: TimeInterval) -> Date {
    Date(timeIntervalSince1970: 1_700_000_000 + seconds)
}

/// A clock a test moves by hand.
final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current = at(0)

    var now: Date { lock.withLock { current } }

    func advance(by seconds: TimeInterval) {
        lock.withLock { current += seconds }
    }
}

extension AnalysisSummary {
    /// A summary in which `fired` flagged something and `notApplicable` didn't apply.
    static func example(score: Double?, fired: [String] = [], notApplicable: [String] = []) -> AnalysisSummary {
        AnalysisSummary(score: score, verdict: score == nil ? "inconclusive" : "example",
                        detectors: fired.map { DetectorResult(id: $0, name: "the \($0) check", status: .flagged, score: 80) }
                            + notApplicable.map { DetectorResult(id: $0, name: "the \($0) check", status: .notApplicable, score: 0) })
    }
}

extension BatchFile {
    static func example(_ name: String, kind: BatchFileKind? = .image, submitted: TimeInterval = 0) -> BatchFile {
        BatchFile(name: name, kind: kind, size: 100, submittedAt: at(submitted))
    }

    /// A finished file with this score.
    static func finished(_ name: String, kind: BatchFileKind = .image, score: Double?, fired: [String] = [], notApplicable: [String] = []) -> BatchFile {
        var file = example(name, kind: kind)
        file.start()
        file.complete(with: .example(score: score, fired: fired, notApplicable: notApplicable), at: at(1))
        return file
    }

    static func failed(_ name: String, message: String = "it's corrupt") -> BatchFile {
        var file = example(name)
        file.fail(Failure(code: "analysis_failed", message: message), at: at(1))
        return file
    }
}

extension ReviewBatch {
    static func example(_ files: [BatchFile]) throws -> ReviewBatch {
        var batch = ReviewBatch(createdAt: at(0))
        for file in files {
            try batch.add(file, limit: 100)
        }
        return batch
    }
}

/// Keeps batches in memory, and fails on request.
final class MemoryStorage: BatchStorage, @unchecked Sendable {
    struct Full: Error {}

    private let lock = NSLock()
    private var saved: [UUID: ReviewBatch] = [:]
    private var reports: [UUID: Data] = [:]
    private var failing = false

    func setFailing(_ failing: Bool) { lock.withLock { self.failing = failing } }
    func setReport(_ report: Data, for file: UUID) { lock.withLock { reports[file] = report } }

    func save(_ batch: ReviewBatch) throws {
        try lock.withLock {
            if failing { throw Full() }
            saved[batch.id] = batch
        }
    }

    func loadBatches() throws -> [ReviewBatch] { lock.withLock { Array(saved.values) } }
    func report(for file: UUID) throws -> Data? { lock.withLock { reports[file] } }
}
