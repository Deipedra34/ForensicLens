import Foundation
import JobQueue
import Vapor

/// Told how a job is going. Only batches need this; a job submitted on its
/// own is polled through the queue's records.
struct JobObserver: Sendable {
    var started: @Sendable () async -> Void
    var finished: @Sendable (Result<AnalysisResult, any Error>) async -> Void
}

extension ServerContext {
    /// Queues the analysis of a stored upload. The upload is deleted when
    /// the job ends, or right away if it's refused.
    ///
    /// - Throws: A 503 `APIError` with `Retry-After` when the queue is full.
    func submitJob(id: UUID = UUID(), upload url: URL, kind: MediaKind, observer: JobObserver? = nil) async throws -> JobRecord<AnalysisResult> {
        let record: JobRecord<AnalysisResult>
        do {
            // Kept reports are filed under their job's id.
            record = try await queue.submit(id: id) { [self] in
                await observer?.started()
                let result: Result<AnalysisResult, any Error>
                do {
                    let report = try await Blocking.run { [pipeline] in try pipeline.analyze(at: url, kind: kind) }
                    try persist(id: id, upload: url, report: report)
                    result = .success(AnalysisResult(kind: kind, report: report))
                } catch {
                    result = .failure(error)
                }
                // Gone before anyone is told the job is over.
                uploads.remove(url)
                await observer?.finished(result)
                return try result.get()
            }
        } catch {
            uploads.remove(url)
            guard case JobQueueError.queueFull(let capacity) = error else { throw error }
            var headers = HTTPHeaders()
            headers.add(name: .retryAfter, value: String(JobsController.retryAfterSeconds))
            throw APIError(status: .serviceUnavailable, code: "queue_full",
                           message: "the job queue is full (\(capacity) job(s) already waiting); retry later", headers: headers)
        }
        await jobKinds.set(kind, for: record.id)
        return record
    }
}
