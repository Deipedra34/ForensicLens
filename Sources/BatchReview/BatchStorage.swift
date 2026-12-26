import Foundation

/// Somewhere batches are kept beyond the server's memory. Without one they
/// expire; with one they don't, and they're back after a restart.
public protocol BatchStorage: Sendable {
    /// Writes the batch, replacing any earlier version of it.
    func save(_ batch: ReviewBatch) throws
    /// Every batch saved before.
    func loadBatches() throws -> [ReviewBatch]
    /// A file's kept report, or `nil` when there's none.
    func report(for file: UUID) throws -> Data?
}

extension ReviewBatch {
    /// This batch as it stands after a restart: a file whose analysis the
    /// restart interrupted has failed, since its job is gone.
    func afterRestart(at date: Date) -> ReviewBatch {
        var batch = self
        for file in files where !file.status.isFinished {
            batch.update(file.id) {
                $0.fail(BatchFile.Failure(code: "interrupted", message: "the server stopped before this file was analyzed; upload it again"), at: date)
            }
        }
        return batch
    }
}
