import Foundation

/// One job's state: its status, when it was submitted, started, and
/// finished, and either its output or why it failed.
///
/// Every change goes through `start`, `complete`, or `fail`, which check
/// the move against `JobStatus.canTransition(to:)` and throw
/// `JobQueueError.invalidTransition` instead of applying one the state
/// machine doesn't allow. A value type, so a copy handed out by the queue
/// is a consistent snapshot that later changes don't touch.
public struct JobRecord<Output: Sendable>: Sendable, Identifiable {
    public let id: UUID
    public let submittedAt: Date
    public private(set) var status: JobStatus = .queued
    public private(set) var startedAt: Date?
    public private(set) var finishedAt: Date?
    /// The job's result, once it's `complete`.
    public private(set) var output: Output?
    /// Why the job failed, once it's `failed`.
    public private(set) var failureReason: String?

    public init(id: UUID = UUID(), submittedAt: Date) {
        self.id = id
        self.submittedAt = submittedAt
    }

    /// `queued -> running`.
    public mutating func start(at date: Date) throws {
        try move(to: .running)
        startedAt = date
    }

    /// `running -> complete`, keeping `output`.
    public mutating func complete(with output: Output, at date: Date) throws {
        try move(to: .complete)
        self.output = output
        finishedAt = date
    }

    /// `running -> failed`, keeping `reason`.
    public mutating func fail(reason: String, at date: Date) throws {
        try move(to: .failed)
        failureReason = reason
        finishedAt = date
    }

    private mutating func move(to next: JobStatus) throws {
        guard status.canTransition(to: next) else {
            throw JobQueueError.invalidTransition(from: status, to: next)
        }
        status = next
    }
}
