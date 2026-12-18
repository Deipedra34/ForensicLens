import Foundation
import Testing
@testable import JobQueue

/// The job state machine on its own: which status changes are allowed, and
/// that `JobRecord` applies the allowed ones (with their timestamps and
/// results) and refuses the rest without changing anything.
///
/// Written with Swift Testing rather than XCTest, like the rest of the
/// server's tests, so they run with nothing but a Swift toolchain (XCTest
/// on macOS comes with Xcode, not with the Command Line Tools).
@Suite struct JobStateMachineTests {
    private let start = Date(timeIntervalSince1970: 1_000)

    @Test func onlyForwardTransitionsAreAllowed() {
        let allowed: Set<String> = ["queued->running", "running->complete", "running->failed"]
        for from in JobStatus.allCases {
            for to in JobStatus.allCases {
                let key = "\(from.rawValue)->\(to.rawValue)"
                #expect(from.canTransition(to: to) == allowed.contains(key), "\(key)")
            }
        }
    }

    @Test func onlyCompleteAndFailedAreFinished() {
        #expect(!JobStatus.queued.isFinished)
        #expect(!JobStatus.running.isFinished)
        #expect(JobStatus.complete.isFinished)
        #expect(JobStatus.failed.isFinished)
    }

    @Test func aNewRecordIsQueued() {
        let record = JobRecord<Int>(submittedAt: start)
        #expect(record.status == .queued)
        #expect(record.submittedAt == start)
        #expect(record.startedAt == nil)
        #expect(record.finishedAt == nil)
        #expect(record.output == nil)
        #expect(record.failureReason == nil)
    }

    @Test func queuedRunningComplete() throws {
        var record = JobRecord<String>(submittedAt: start)
        try record.start(at: start.addingTimeInterval(1))
        #expect(record.status == .running)
        #expect(record.startedAt == start.addingTimeInterval(1))

        try record.complete(with: "report", at: start.addingTimeInterval(5))
        #expect(record.status == .complete)
        #expect(record.output == "report")
        #expect(record.finishedAt == start.addingTimeInterval(5))
        #expect(record.failureReason == nil)
    }

    @Test func queuedRunningFailed() throws {
        var record = JobRecord<String>(submittedAt: start)
        try record.start(at: start)
        try record.fail(reason: "FFmpeg is not available", at: start.addingTimeInterval(2))
        #expect(record.status == .failed)
        #expect(record.failureReason == "FFmpeg is not available")
        #expect(record.finishedAt == start.addingTimeInterval(2))
        #expect(record.output == nil)
    }

    @Test func aJobCantFinishWithoutRunning() {
        var record = JobRecord<String>(submittedAt: start)
        #expect(throws: JobQueueError.invalidTransition(from: .queued, to: .complete)) {
            try record.complete(with: "report", at: start)
        }
        #expect(throws: JobQueueError.invalidTransition(from: .queued, to: .failed)) {
            try record.fail(reason: "x", at: start)
        }
        #expect(record.status == .queued)
        #expect(record.output == nil)
        #expect(record.finishedAt == nil)
    }

    @Test func aFinishedJobNeverChangesAgain() throws {
        var record = JobRecord<String>(submittedAt: start)
        try record.start(at: start)
        try record.complete(with: "first", at: start)

        #expect(throws: JobQueueError.invalidTransition(from: .complete, to: .running)) {
            try record.start(at: start)
        }
        #expect(throws: JobQueueError.invalidTransition(from: .complete, to: .complete)) {
            try record.complete(with: "second", at: start)
        }
        #expect(throws: JobQueueError.invalidTransition(from: .complete, to: .failed)) {
            try record.fail(reason: "late", at: start)
        }
        #expect(record.status == .complete)
        #expect(record.output == "first")
        #expect(record.failureReason == nil)
    }

    @Test func aRunningJobCantStartTwice() throws {
        var record = JobRecord<String>(submittedAt: start)
        try record.start(at: start)
        #expect(throws: JobQueueError.invalidTransition(from: .running, to: .running)) {
            try record.start(at: start.addingTimeInterval(1))
        }
        #expect(record.startedAt == start)
    }

    @Test func errorsDescribeThemselves() {
        #expect(JobQueueError.queueFull(capacity: 3).description == "the job queue is full (3 job(s) already waiting); try again later")
        #expect(JobQueueError.invalidTransition(from: .complete, to: .running).description == "a complete job can't become running")
    }
}
