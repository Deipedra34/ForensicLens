import BatchReview
import Foundation
import Testing
import Vapor
import VaporTesting
@testable import ForensicLensServer

/// Batches go when the server's TTL says so, unless --persist-dir keeps them.
@Suite struct BatchRetentionTests {
    @Test func aBatchExpiresWithItsReportsAndReviews() async throws {
        var configuration = ServerConfiguration.forTests()
        configuration.reportTTL = 60
        try await withServer(configuration) { client, context in
            let id = try await client.createBatch()
            let file = try await client.addFile("a.ppm", TestFiles.smallImage(), to: id)
            let batch = try await client.waitForBatch(id)
            #expect(try await client.review(file.id, in: id, json: #"{"status":"cleared"}"#).status == .ok)
            let expiry = try #require(batch.batch.expiresAt)
            let finished = try #require(batch.files.first?.finishedAt)
            #expect(expiry.timeIntervalSince(finished) == 60)

            // Dates in answers are rounded to the second.
            await context.purgeExpiredJobs(now: finished.addingTimeInterval(58))
            #expect(try await client.sendRequest(.GET, "batches/\(id)").status == .ok)
            await context.purgeExpiredJobs(now: finished.addingTimeInterval(62))
            for path in ["batches/\(id)", "batches/\(id)/export", "batches/\(id)/files/\(file.id)/report", "jobs/\(file.id)"] {
                #expect(try await client.sendRequest(.GET, path).status == .notFound, "\(path)")
            }
            #expect(try await context.batches.report(for: file.id) == nil)
        }
    }

    @Test func housekeepingExpiresBatchesByItself() async throws {
        var configuration = ServerConfiguration.forTests()
        configuration.reportTTL = 1
        try await withServer(configuration) { client, _ in
            let id = try await client.createBatch()
            let deadline = Date().addingTimeInterval(30)
            while try await client.sendRequest(.GET, "batches/\(id)").status != .notFound {
                guard Date() < deadline else {
                    Issue.record("the batch is still there")
                    return
                }
                try await Task.sleep(nanoseconds: 100_000_000)
            }
        }
    }
}
