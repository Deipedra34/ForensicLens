import Foundation

/// Every batch the server knows, and their files' reports.
///
/// In memory only. Batches go once the caller purges them (see
/// `purge(settledBefore:)`), taking their reports with them.
public actor BatchStore {
    public nonisolated let maximumFiles: Int

    private let now: @Sendable () -> Date
    private var batches: [UUID: ReviewBatch] = [:]
    /// The finished files' reports, exactly as the analysis encoded them.
    private var reports: [UUID: Data] = [:]

    /// - Parameters:
    ///   - maximumFiles: The most files one batch may have (at least 1).
    ///   - now: The clock used for timestamps.
    public init(maximumFiles: Int, now: @escaping @Sendable () -> Date = { Date() }) {
        self.maximumFiles = max(1, maximumFiles)
        self.now = now
    }

    // MARK: - Reading

    public func batch(_ id: UUID) throws -> ReviewBatch {
        guard let batch = batches[id] else { throw BatchReviewError.unknownBatch(id) }
        return batch
    }

    /// Every batch, newest first.
    public func allBatches() -> [ReviewBatch] {
        batches.values.sorted { ($0.createdAt, $0.id.uuidString) > ($1.createdAt, $1.id.uuidString) }
    }

    /// A finished file's report, or `nil` when it has none.
    public func report(for file: UUID) throws -> Data? {
        reports[file]
    }

    // MARK: - Changing

    public func createBatch() throws -> ReviewBatch {
        let batch = ReviewBatch(createdAt: now())
        batches[batch.id] = batch
        return batch
    }

    /// Adds a file, taking up one of the batch's places at once: uploads
    /// arriving together can't exceed the limit between them.
    public func add(_ file: BatchFile, to id: UUID) throws {
        var batch = try batch(id)
        try batch.add(file, limit: maximumFiles)
        batches[id] = batch
    }

    /// Takes back a file whose job was refused.
    public func remove(_ file: UUID, from id: UUID) {
        batches[id]?.remove(file)
    }

    public func start(_ file: UUID, in id: UUID) {
        batches[id]?.update(file) { $0.start() }
    }

    public func complete(_ file: UUID, in id: UUID, summary: AnalysisSummary, report: Data) {
        guard batches[id]?.file(file)?.status.isFinished == false else { return }
        reports[file] = report
        let date = now()
        batches[id]?.update(file) { $0.complete(with: summary, at: date) }
    }

    /// Records one file's failure. The batch's other files aren't affected.
    public func fail(_ file: UUID, in id: UUID, _ failure: BatchFile.Failure) {
        let date = now()
        batches[id]?.update(file) { $0.fail(failure, at: date) }
    }

    /// Records the reviewer's decision about a file, replacing any earlier one.
    @discardableResult
    public func review(_ file: UUID, in id: UUID, status: ReviewStatus, note: String) throws -> Review {
        var batch = try batch(id)
        let review = try Review(status: status, note: note, at: now())
        try batch.setReview(review, for: file)
        batches[id] = batch
        return review
    }

    /// Forgets every batch that settled before `cutoff` (see
    /// `ReviewBatch.settledAt`) with its reports and reviews, and returns
    /// their ids.
    @discardableResult
    public func purge(settledBefore cutoff: Date) -> [UUID] {
        let expired = batches.values.filter { batch in batch.settledAt.map { $0 < cutoff } ?? false }
        for batch in expired {
            batches.removeValue(forKey: batch.id)
            for file in batch.files {
                reports.removeValue(forKey: file.id)
            }
        }
        return expired.map(\.id)
    }
}
