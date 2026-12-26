import BatchReview
import Foundation
import Testing
import Vapor
import VaporTesting
@testable import ForensicLensServer

/// Recording decisions over HTTP.
@Suite struct BatchReviewEndpointTests {
    @Test func aReviewIsKeptApartFromTheAnalysis() async throws {
        try await withServer { client, _ in
            let id = try await client.createBatch()
            let file = try await client.addFile("a.ppm", TestFiles.smallImage(), to: id)
            let before = try #require(try await client.waitForBatch(id).files.first)
            let reportBefore = try await client.sendRequest(.GET, "batches/\(id)/files/\(file.id)/report").body

            let response = try await client.review(file.id, in: id, json: #"{"status":"cleared","note":" fine "}"#)
            #expect(response.status == .ok)
            #expect(try response.content.decode(ReviewResponse.self).review.note == "fine")

            let batch = try await client.batch(id)
            let after = try #require(batch.files.first)
            #expect(after.review.status == .cleared)
            #expect(after.summary == before.summary)
            #expect(batch.batch.reviewedCount == 1)
            #expect(try await client.sendRequest(.GET, "batches/\(id)/files/\(file.id)/report").body == reportBefore)
        }
    }

    @Test func badReviewsAreClearErrors() async throws {
        try await withServer { client, _ in
            let id = try await client.createBatch()
            let file = try await client.addFile("a.txt", [1], to: id)
            let tooLong = String(repeating: "x", count: Review.maximumNoteLength + 1)
            for body in [#"{"status":"guilty"}"#, #"{"note":"x"}"#, "not json", "", #"{"status":"cleared","note":"\#(tooLong)"}"#] {
                let response = try await client.review(file.id, in: id, json: body)
                #expect(response.status == .badRequest)
                #expect(response.apiError?.code == "bad_request")
            }
            let form = try await client.sendRequest(.PUT, "batches/\(id)/files/\(file.id)/review",
                                                    headers: ["Content-Type": "application/x-www-form-urlencoded"], body: ByteBuffer(string: "status=cleared"))
            #expect(form.status == .badRequest)
            #expect(try await client.review(UUID(), in: id, json: #"{"status":"cleared"}"#).apiError?.code == "file_not_found")
            #expect(try await client.review(file.id, in: UUID().uuidString, json: #"{"status":"cleared"}"#).apiError?.code == "batch_not_found")
            #expect(try await client.batch(id).files.first?.review == Review.none)
        }
    }
}
