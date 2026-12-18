import Foundation
import Testing
@testable import JobQueue

/// Expiry: `purge(finishedBefore:)` forgets finished jobs older than the
/// cutoff and leaves everything else, including old jobs still waiting or
/// running.
@Suite struct JobQueueExpiryTests {
    @Test func finishedJobsOlderThanTheCutoffArePurged() async throws {
        let clock = ManualClock()
        let queue = JobQueue<Int>(workerCount: 1, capacity: 1, now: { clock.now })
        let old = try await queue.submit { 1 }
        _ = await queue.waitUntilFinished(old.id)

        clock.advance(by: 60)
        let recent = try await queue.submit { 2 }
        _ = await queue.waitUntilFinished(recent.id)

        let purged = await queue.purge(finishedBefore: clock.now.addingTimeInterval(-30))
        #expect(purged == [old.id])
        #expect(await queue.record(for: old.id) == nil)
        #expect(await queue.record(for: recent.id)?.output == 2)
    }

    @Test func theCutoffIsExclusive() async throws {
        let clock = ManualClock()
        let queue = JobQueue<Int>(workerCount: 1, capacity: 1, now: { clock.now })
        let job = try await queue.submit { 1 }
        _ = await queue.waitUntilFinished(job.id)
        #expect(await queue.purge(finishedBefore: clock.now).isEmpty)
        #expect(await queue.purge(finishedBefore: clock.now.addingTimeInterval(0.001)) == [job.id])
    }

    @Test func failedJobsExpireToo() async throws {
        let clock = ManualClock()
        let queue = JobQueue<Int>(workerCount: 1, capacity: 1, now: { clock.now })
        let job = try await queue.submit { throw TestFailure(description: "unsupported video") }
        _ = await queue.waitUntilFinished(job.id)
        clock.advance(by: 10)
        #expect(await queue.purge(finishedBefore: clock.now) == [job.id])
    }

    @Test func queuedAndRunningJobsAreNeverPurged() async throws {
        let clock = ManualClock()
        let queue = JobQueue<Int>(workerCount: 1, capacity: 1, now: { clock.now })
        let gate = Gate()
        let running = try await queue.submit {
            await gate.wait()
            return 1
        }
        let queued = try await queue.submit { 2 }

        clock.advance(by: 86_400)
        #expect(await queue.purge(finishedBefore: clock.now).isEmpty)
        #expect(await queue.record(for: running.id)?.status == .running)
        #expect(await queue.record(for: queued.id)?.status == .queued)

        await gate.open()
        _ = await queue.waitUntilFinished(queued.id)
    }

    @Test func purgedJobsNoLongerCount() async throws {
        let clock = ManualClock()
        let queue = JobQueue<Int>(workerCount: 2, capacity: 0, now: { clock.now })
        let a = try await queue.submit { 1 }
        let b = try await queue.submit { 2 }
        _ = await queue.waitUntilFinished(a.id)
        _ = await queue.waitUntilFinished(b.id)
        #expect(await queue.statistics().finished == 2)

        clock.advance(by: 1)
        await queue.purge(finishedBefore: clock.now)
        #expect(await queue.statistics() == JobQueueStatistics(queued: 0, running: 0, finished: 0, workerCount: 2, capacity: 0))
    }
}
