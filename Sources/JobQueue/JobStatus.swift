import Foundation

/// Where a job is in its life: waiting for a worker, being worked on, or
/// finished one way or the other.
///
/// The only moves allowed are `queued -> running` and `running ->
/// complete | failed`. A finished job never changes again, and a job can't
/// finish without having run. `JobRecord` enforces this on every change,
/// so a bug in the queue shows up as a thrown `JobQueueError` instead of a
/// job that silently reports the wrong state.
public enum JobStatus: String, Sendable, Codable, CaseIterable {
    /// Accepted, waiting for a free worker.
    case queued
    /// A worker is processing it.
    case running
    /// Finished, with a result.
    case complete
    /// Finished, with an error saying why.
    case failed

    /// Whether the job is done (successfully or not) and will never change again.
    public var isFinished: Bool {
        self == .complete || self == .failed
    }

    /// Whether a job in this status may move to `next`.
    public func canTransition(to next: JobStatus) -> Bool {
        switch (self, next) {
        case (.queued, .running), (.running, .complete), (.running, .failed):
            return true
        default:
            return false
        }
    }
}

/// What can go wrong when submitting a job or changing its status.
public enum JobQueueError: Error, Equatable, CustomStringConvertible {
    /// Every worker is busy and `capacity` jobs are already waiting.
    case queueFull(capacity: Int)
    /// A status change the state machine doesn't allow (see `JobStatus`).
    case invalidTransition(from: JobStatus, to: JobStatus)
    /// A job was submitted with an id the queue already has.
    case duplicateID(UUID)

    public var description: String {
        switch self {
        case .queueFull(let capacity):
            return "the job queue is full (\(capacity) job(s) already waiting); try again later"
        case .invalidTransition(let from, let to):
            return "a \(from.rawValue) job can't become \(to.rawValue)"
        case .duplicateID(let id):
            return "there's already a job with id \(id.uuidString.lowercased())"
        }
    }
}
