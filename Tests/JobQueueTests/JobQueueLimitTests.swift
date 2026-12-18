import Foundation
import Testing
@testable import JobQueue

/// The queue's limits: no more than `workerCount` jobs at once, no more
/// than `capacity` waiting, and a clear refusal instead of a job accepted
/// past them.
@Suite struct JobQueueLimitTests {
    @Test func aFullQueueRefusesNewJobs() async throws {
        let queue = JobQueue<Int>(workerCount: 1, capacity: 1)
        let gate = Gate()
        let running = try await queue.submit {
            await gate.wait()
            return 1
        }
        let waiting = try await queue.submit { 2 }

        await #expect(throws: JobQueueError.queueFull(capacity: 1)) {
            try await queue.submit { 3 }
        }
        // The refused job left no trace.
        #expect(await queue.statistics() == JobQueueStatistics(queued: 1, running: 1, finished: 0, workerCount: 1, capacity: 1))

        await gate.open()
        _ = await queue.waitUntilFinished(running.id)
        _ = await queue.waitUntilFinished(waiting.id)
    }

    @Test func aQueueAcceptsJobsAgainOnceSpaceFrees() async throws {
        let queue = JobQueue<Int>(workerCount: 1, capacity: 0)
        let gate = Gate()
        let first = try await queue.submit {
            await gate.wait()
            return 1
        }
        await #expect(throws: JobQueueError.queueFull(capacity: 0)) {
            try await queue.submit { 2 }
        }

        await gate.open()
        _ = await queue.waitUntilFinished(first.id)
        let second = try await queue.submit { 2 }
        let finished = try #require(await queue.waitUntilFinished(second.id))
        #expect(finished.output == 2)
    }

    @Test func aFreeWorkerTakesAJobEvenWithZeroCapacity() async throws {
        let queue = JobQueue<Int>(workerCount: 2, capacity: 0)
        let gate = Gate()
        let a = try await queue.submit {
            await gate.wait()
            return 1
        }
        let b = try await queue.submit {
            await gate.wait()
            return 2
        }
        #expect(a.status == .running)
        #expect(b.status == .running)
        await #expect(throws: JobQueueError.queueFull(capacity: 0)) {
            try await queue.submit { 3 }
        }
        await gate.open()
        _ = await queue.waitUntilFinished(a.id)
        _ = await queue.waitUntilFinished(b.id)
    }

    @Test func noMoreThanWorkerCountJobsRunAtOnce() async throws {
        let queue = JobQueue<Int>(workerCount: 2, capacity: 4)
        let gate = Gate()
        let tracker = Tracker()
        var ids: [UUID] = []
        for index in 0..<6 {
            let record = try await queue.submit {
                await tracker.begin(index)
                await gate.wait()
                await tracker.end()
                return index
            }
            ids.append(record.id)
        }
        #expect(await queue.statistics() == JobQueueStatistics(queued: 4, running: 2, finished: 0, workerCount: 2, capacity: 4))

        await gate.open()
        for id in ids {
            _ = await queue.waitUntilFinished(id)
        }
        #expect(await tracker.maximumRunning <= 2)
        #expect(await queue.statistics() == JobQueueStatistics(queued: 0, running: 0, finished: 6, workerCount: 2, capacity: 4))
    }

    @Test func waitingJobsStartOldestFirst() async throws {
        let queue = JobQueue<Int>(workerCount: 1, capacity: 5)
        let gate = Gate()
        let tracker = Tracker()
        var ids: [UUID] = []
        for index in 0..<5 {
            let record = try await queue.submit {
                await tracker.begin(index)
                if index == 0 { await gate.wait() }
                await tracker.end()
                return index
            }
            ids.append(record.id)
        }
        await gate.open()
        for id in ids {
            _ = await queue.waitUntilFinished(id)
        }
        #expect(await tracker.started == [0, 1, 2, 3, 4])
        #expect(await tracker.maximumRunning == 1)
    }

    @Test func aFailedJobFreesItsWorker() async throws {
        let queue = JobQueue<Int>(workerCount: 1, capacity: 1)
        let failing = try await queue.submit { throw TestFailure(description: "boom") }
        let next = try await queue.submit { 9 }
        #expect(await queue.waitUntilFinished(failing.id)?.status == .failed)
        #expect(await queue.waitUntilFinished(next.id)?.output == 9)
    }

    @Test func aCallerChosenIDIsKeptAndCantBeReused() async throws {
        let queue = JobQueue<Int>(workerCount: 1, capacity: 1)
        let id = UUID()
        let record = try await queue.submit(id: id) { 1 }
        #expect(record.id == id)
        _ = await queue.waitUntilFinished(id)
        await #expect(throws: JobQueueError.duplicateID(id)) {
            try await queue.submit(id: id) { 2 }
        }
        #expect(await queue.record(for: id)?.output == 1)
    }

    @Test func limitsAreClampedToSensibleMinimums() {
        let queue = JobQueue<Int>(workerCount: 0, capacity: -3)
        #expect(queue.workerCount == 1)
        #expect(queue.capacity == 0)
    }
}
