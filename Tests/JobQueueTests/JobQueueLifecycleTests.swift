import Foundation
import Testing
@testable import JobQueue

/// Jobs going through the queue: queued -> running -> complete or failed,
/// with their output or error, and the records the queue hands out along
/// the way.
@Suite struct JobQueueLifecycleTests {
    @Test func aJobRunsToCompletionWithItsOutput() async throws {
        let queue = JobQueue<String>(workerCount: 1, capacity: 1)
        let submitted = try await queue.submit { "report" }
        #expect(submitted.status == .running)

        let finished = try #require(await queue.waitUntilFinished(submitted.id))
        #expect(finished.status == .complete)
        #expect(finished.output == "report")
        #expect(finished.failureReason == nil)
        #expect(finished.startedAt != nil)
        #expect(finished.finishedAt != nil)
    }

    @Test func aThrowingJobFailsWithItsErrorDescription() async throws {
        let queue = JobQueue<String>(workerCount: 1, capacity: 1)
        let submitted = try await queue.submit { throw TestFailure(description: "could not read the video") }

        let finished = try #require(await queue.waitUntilFinished(submitted.id))
        #expect(finished.status == .failed)
        #expect(finished.failureReason == "could not read the video")
        #expect(finished.output == nil)
    }

    @Test func aJobWaitsWhileTheOnlyWorkerIsBusyThenRuns() async throws {
        let queue = JobQueue<Int>(workerCount: 1, capacity: 2)
        let gate = Gate()
        let first = try await queue.submit {
            await gate.wait()
            return 1
        }
        let second = try await queue.submit { 2 }
        #expect(first.status == .running)
        #expect(second.status == .queued)
        #expect(await queue.record(for: second.id)?.status == .queued)
        #expect(await queue.record(for: second.id)?.startedAt == nil)

        await gate.open()
        let firstDone = try #require(await queue.waitUntilFinished(first.id))
        #expect(firstDone.output == 1)

        let secondDone = try #require(await queue.waitUntilFinished(second.id))
        #expect(secondDone.status == .complete)
        #expect(secondDone.output == 2)
    }

    @Test func recordsAreSnapshots() async throws {
        let queue = JobQueue<Int>(workerCount: 1, capacity: 0)
        let gate = Gate()
        let submitted = try await queue.submit {
            await gate.wait()
            return 7
        }
        let duringRun = try #require(await queue.record(for: submitted.id))
        await gate.open()
        _ = await queue.waitUntilFinished(submitted.id)

        #expect(duringRun.status == .running)
        #expect(duringRun.output == nil)
        #expect(await queue.record(for: submitted.id)?.status == .complete)
    }

    @Test func unknownIDsHaveNoRecord() async {
        let queue = JobQueue<Int>(workerCount: 1, capacity: 1)
        #expect(await queue.record(for: UUID()) == nil)
        #expect(await queue.waitUntilFinished(UUID()) == nil)
    }

    @Test func waitingOnAFinishedJobReturnsAtOnce() async throws {
        let queue = JobQueue<Int>(workerCount: 1, capacity: 1)
        let submitted = try await queue.submit { 3 }
        _ = await queue.waitUntilFinished(submitted.id)
        let again = try #require(await queue.waitUntilFinished(submitted.id))
        #expect(again.output == 3)
    }

    @Test func severalWaitersOnOneJobAreAllResumed() async throws {
        let queue = JobQueue<Int>(workerCount: 1, capacity: 1)
        let gate = Gate()
        let submitted = try await queue.submit {
            await gate.wait()
            return 5
        }
        async let a = queue.waitUntilFinished(submitted.id)
        async let b = queue.waitUntilFinished(submitted.id)
        await gate.open()
        let results = await [a, b]
        #expect(results.map { $0?.output } == [5, 5])
    }

    @Test func timestampsComeFromTheQueuesClock() async throws {
        let clock = ManualClock()
        let queue = JobQueue<Int>(workerCount: 1, capacity: 1, now: { clock.now })
        let submitted = try await queue.submit { 1 }
        let finished = try #require(await queue.waitUntilFinished(submitted.id))
        #expect(finished.submittedAt == clock.now)
        #expect(finished.startedAt == clock.now)
        #expect(finished.finishedAt == clock.now)
    }
}
