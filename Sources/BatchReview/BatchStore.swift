import Foundation

/// Every batch the server knows, and their files' reports.
///
/// Without a `BatchStorage` everything is in memory only, and batches go
/// once the caller purges them (see `purge(settledBefore:)`), taking their
/// reports with them. With one, every change is saved, nothing is purged,
/// and reports are read back from it instead of being held in memory.
public actor BatchStore {
    public nonisolated let maximumFiles: Int

    private let storage: (any BatchStorage)?
    private let now: @Sendable () -> Date
    private var batches: [UUID: ReviewBatch] = [:]
    /// The finished files' reports, exactly as the analysis encoded them.
    private var reports: [UUID: Data] = [:]

    /// - Parameters:
    ///   - maximumFiles: The most files one batch may have (at least 1).
    ///   - storage: Where batches are kept, if they are.
    ///   - now: The clock used for timestamps.
    /// - Throws: Whatever `storage` does when its batches can't be read.
    public init(maximumFiles: Int, storage: (any BatchStorage)? = nil, now: @escaping @Sendable () -> Date = { Date() }) throws {
        self.maximumFiles = max(1, maximumFiles)
        self.storage = storage
        self.now = now
        for batch in try storage?.loadBatches() ?? [] {
            batches[batch.id] = batch.afterRestart(at: now())
        }
    }

    /// Whether batches are kept until someone deletes them, rather than
    /// expiring.
    public nonisolated var keepsBatches: Bool {
        storage != nil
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
        if let storage { return try storage.report(for: file) }
        return reports[file]
    }

    // MARK: - Changing

    public func createBatch() throws -> ReviewBatch {
        let batch = ReviewBatch(createdAt: now())
        try save(batch)
        return batch
    }

    /// Adds a file, taking up one of the batch's places at once: uploads
    /// arriving together can't exceed the limit between them.
    public func add(_ file: BatchFile, to id: UUID) throws {
        var batch = try batch(id)
        try batch.add(file, limit: maximumFiles)
        try save(batch)
    }

    /// Takes back a file whose job was refused.
    public func remove(_ file: UUID, from id: UUID) {
        progress(in: id) { $0.remove(file) }
    }

    public func start(_ file: UUID, in id: UUID) {
        progress(in: id) { $0.update(file) { $0.start() } }
    }

    public func complete(_ file: UUID, in id: UUID, summary: AnalysisSummary, report: Data) {
        guard batches[id]?.file(file)?.status.isFinished == false else { return }
        if storage == nil { reports[file] = report }
        let date = now()
        progress(in: id) { $0.update(file) { $0.complete(with: summary, at: date) } }
    }

    /// Records one file's failure. The batch's other files aren't affected.
    public func fail(_ file: UUID, in id: UUID, _ failure: BatchFile.Failure) {
        let date = now()
        progress(in: id) { $0.update(file) { $0.fail(failure, at: date) } }
    }

    /// Records the reviewer's decision about a file, replacing any earlier one.
    @discardableResult
    public func review(_ file: UUID, in id: UUID, status: ReviewStatus, note: String) throws -> Review {
        var batch = try batch(id)
        let review = try Review(status: status, note: note, at: now())
        try batch.setReview(review, for: file)
        try save(batch)
        return review
    }

    /// Forgets every batch that settled before `cutoff` (see
    /// `ReviewBatch.settledAt`) with its reports and reviews, and returns
    /// their ids. Batches with a storage behind them are kept.
    @discardableResult
    public func purge(settledBefore cutoff: Date) -> [UUID] {
        guard !keepsBatches else { return [] }
        let expired = batches.values.filter { batch in batch.settledAt.map { $0 < cutoff } ?? false }
        for batch in expired {
            batches.removeValue(forKey: batch.id)
            for file in batch.files {
                reports.removeValue(forKey: file.id)
            }
        }
        return expired.map(\.id)
    }

    /// Saves a batch someone is waiting for. Memory changes only once the
    /// save worked, so an answer never claims more than what's kept.
    private func save(_ batch: ReviewBatch) throws {
        try storage?.save(batch)
        batches[batch.id] = batch
    }

    /// Records how an analysis is going. Nobody is waiting to be told that a
    /// save failed here, and the result mustn't be lost over it: memory has
    /// it, and the batch's next save writes it again.
    private func progress(in id: UUID, _ change: (inout ReviewBatch) -> Void) {
        guard var batch = batches[id] else { return }
        change(&batch)
        batches[id] = batch
        try? storage?.save(batch)
    }
}
