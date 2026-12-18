import Foundation
import JobQueue

/// What the route handlers share for one server run.
final class ServerContext: Sendable {
    let configuration: ServerConfiguration
    let pipeline: AnalysisPipeline
    let uploads: UploadStore
    let queue: JobQueue<AnalysisResult>
    let jobKinds = JobKinds()

    init(configuration: ServerConfiguration, pipeline: AnalysisPipeline, uploads: UploadStore) {
        self.configuration = configuration
        self.pipeline = pipeline
        self.uploads = uploads
        queue = JobQueue(workerCount: configuration.workers, capacity: configuration.queueCapacity)
    }

    /// Forgets every job that finished more than `reportTTL` seconds
    /// before `now`, with its report, and returns their ids.
    @discardableResult
    func purgeExpiredJobs(now: Date = Date()) async -> [UUID] {
        let expired = await queue.purge(finishedBefore: now.addingTimeInterval(-configuration.reportTTL))
        await jobKinds.remove(expired)
        return expired
    }

    /// How often expired jobs are looked for: often enough that a report
    /// outlives its TTL by at most 30 seconds (or by its TTL, when that's
    /// shorter).
    var purgeInterval: TimeInterval {
        min(configuration.reportTTL, 30)
    }
}

/// A finished asynchronous job's output.
struct AnalysisResult: Sendable {
    var kind: MediaKind
    /// The report, as JSON.
    var report: Data
}

/// The media kind of each job, so a job's status can say what it's
/// analyzing before it has a result. Forgotten along with the job.
actor JobKinds {
    private var kinds: [UUID: MediaKind] = [:]

    func set(_ kind: MediaKind, for id: UUID) {
        kinds[id] = kind
    }

    func kind(for id: UUID) -> MediaKind? {
        kinds[id]
    }

    func remove(_ ids: [UUID]) {
        for id in ids {
            kinds.removeValue(forKey: id)
        }
    }
}
