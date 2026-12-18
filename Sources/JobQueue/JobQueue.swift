import Foundation

/// A bounded, in-memory queue that runs submitted jobs on a fixed number of
/// workers, oldest first.
///
/// - At most `workerCount` jobs run at once. The rest wait, in order.
/// - At most `capacity` jobs may wait. A job submitted while every worker
///   is busy and the queue already holds `capacity` waiting jobs is refused
///   with `JobQueueError.queueFull`, instead of being accepted and left
///   waiting for an unbounded time (or exhausting memory).
/// - Every job's record stays available, through `record(for:)`, until
///   it's purged (see `purge(finishedBefore:)`).
///
/// It's a single process's queue: nothing is persisted or shared between
/// processes, and jobs that are queued or running when the process exits
/// are lost.
public actor JobQueue<Output: Sendable> {
    /// The work a job does. It runs off the queue's actor; a job that
    /// blocks a thread (a long synchronous computation, a child process)
    /// should hop to a thread of its own rather than tie up Swift's shared
    /// cooperative pool.
    public typealias Work = @Sendable () async throws -> Output

    public nonisolated let workerCount: Int
    public nonisolated let capacity: Int

    private let now: @Sendable () -> Date
    private var records: [UUID: JobRecord<Output>] = [:]
    private var waiting: [(id: UUID, work: Work)] = []
    private var runningCount = 0
    private var finishWaiters: [UUID: [CheckedContinuation<JobRecord<Output>?, Never>]] = [:]

    /// - Parameters:
    ///   - workerCount: How many jobs may run at once (at least 1).
    ///   - capacity: How many jobs may wait for a worker (at least 0).
    ///   - now: The clock used for the records' timestamps.
    public init(workerCount: Int, capacity: Int, now: @escaping @Sendable () -> Date = { Date() }) {
        self.workerCount = max(1, workerCount)
        self.capacity = max(0, capacity)
        self.now = now
    }

    /// Accepts a job and returns its record: `running` if a worker was
    /// free, `queued` otherwise.
    ///
    /// - Parameter id: The job's id; a new random one by default. A caller
    ///   that names something after the job before it runs passes its own.
    /// - Throws: `JobQueueError.queueFull` when every worker is busy and
    ///   `capacity` jobs are already waiting, or `duplicateID` when the
    ///   queue already has a job with this id. Nothing is recorded then.
    @discardableResult
    public func submit(id: UUID = UUID(), _ work: @escaping Work) throws -> JobRecord<Output> {
        guard records[id] == nil else {
            throw JobQueueError.duplicateID(id)
        }
        if runningCount >= workerCount, waiting.count >= capacity {
            throw JobQueueError.queueFull(capacity: capacity)
        }
        let record = JobRecord<Output>(id: id, submittedAt: now())
        records[record.id] = record
        waiting.append((record.id, work))
        startWaitingJobs()
        return records[record.id] ?? record
    }

    /// A snapshot of a job's record, or `nil` for an id the queue doesn't
    /// know (never submitted, or purged).
    public func record(for id: UUID) -> JobRecord<Output>? {
        records[id]
    }

    /// Waits until the job has finished and returns its final record, or
    /// `nil` at once for an id the queue doesn't know.
    public func waitUntilFinished(_ id: UUID) async -> JobRecord<Output>? {
        guard let record = records[id] else { return nil }
        if record.status.isFinished { return record }
        return await withCheckedContinuation { continuation in
            finishWaiters[id, default: []].append(continuation)
        }
    }

    /// How many jobs are waiting, running, and finished (but not yet purged).
    public func statistics() -> JobQueueStatistics {
        var finished = 0
        for record in records.values where record.status.isFinished {
            finished += 1
        }
        return JobQueueStatistics(queued: waiting.count, running: runningCount, finished: finished,
                                  workerCount: workerCount, capacity: capacity)
    }

    /// Forgets every job that finished before `cutoff`, and returns their
    /// ids. Queued and running jobs are never purged, however old.
    ///
    /// This is how finished jobs' results expire: the caller calls it
    /// periodically with "now minus the retention time".
    @discardableResult
    public func purge(finishedBefore cutoff: Date) -> [UUID] {
        var purged: [UUID] = []
        for (id, record) in records {
            guard record.status.isFinished, let finishedAt = record.finishedAt, finishedAt < cutoff else { continue }
            purged.append(id)
        }
        for id in purged {
            records.removeValue(forKey: id)
        }
        return purged
    }

    /// Hands waiting jobs to free workers, oldest first.
    private func startWaitingJobs() {
        while runningCount < workerCount, !waiting.isEmpty {
            let next = waiting.removeFirst()
            guard var record = records[next.id] else { continue }
            do {
                try record.start(at: now())
            } catch {
                continue
            }
            records[next.id] = record
            runningCount += 1
            let work = next.work
            let id = next.id
            // Detached, so the job runs on the global executor rather than
            // inheriting this actor's isolation and holding it for its
            // whole run.
            Task.detached {
                let result: Result<Output, any Error>
                do {
                    result = .success(try await work())
                } catch {
                    result = .failure(error)
                }
                await self.finish(id, with: result)
            }
        }
    }

    /// Records a job's result and frees its worker for the next one.
    private func finish(_ id: UUID, with result: Result<Output, any Error>) {
        runningCount -= 1
        if var record = records[id] {
            switch result {
            case .success(let output):
                try? record.complete(with: output, at: now())
            case .failure(let error):
                try? record.fail(reason: String(describing: error), at: now())
            }
            records[id] = record
        }
        for waiter in finishWaiters.removeValue(forKey: id) ?? [] {
            waiter.resume(returning: records[id])
        }
        startWaitingJobs()
    }
}

/// A count of the queue's jobs by status, plus its limits.
public struct JobQueueStatistics: Sendable, Equatable, Codable {
    public var queued: Int
    public var running: Int
    public var finished: Int
    public var workerCount: Int
    public var capacity: Int

    public init(queued: Int, running: Int, finished: Int, workerCount: Int, capacity: Int) {
        self.queued = queued
        self.running = running
        self.finished = finished
        self.workerCount = workerCount
        self.capacity = capacity
    }
}
