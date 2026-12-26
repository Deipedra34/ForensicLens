import Foundation
import Testing
import Vapor
import VaporTesting
@testable import ForensicLensServer

/// The limits on a batch: how many files, how big, and how many at once.
@Suite struct BatchLimitTests {
    @Test func aBatchTakesNoMoreThanItsLimit() async throws {
        var configuration = ServerConfiguration.forTests()
        configuration.maxBatchFiles = 2
        try await withServer(configuration) { client, context in
            let id = try await client.createBatch()
            try await client.addFile("1.txt", [1], to: id)
            try await client.addFile("2.txt", [1], to: id)
            let third = try await client.upload(MultipartUpload(filename: "3.txt", bytes: [1]), to: "batches/\(id)/files")
            #expect(third.status == .conflict)
            #expect(third.apiError?.code == "batch_full")
            let batch = try await client.batch(id)
            #expect(batch.files.count == 2)
            #expect(batch.limits.maxFiles == 2)
            #expect(TestFiles.uploadsLeft(in: context).isEmpty)
            // Another batch has room of its own.
            try await client.addFile("3.txt", [1], to: try await client.createBatch())
        }
    }

    @Test func aFileOverTheSizeLimitIsRefused() async throws {
        var configuration = ServerConfiguration.forTests()
        configuration.maxUploadBytes = 1000
        try await withServer(configuration) { client, context in
            let id = try await client.createBatch()
            let refused = try await client.upload(MultipartUpload(filename: "big.ppm", bytes: [UInt8](repeating: 0, count: 2000)), to: "batches/\(id)/files")
            #expect(refused.status == .payloadTooLarge)
            #expect(refused.apiError?.code == "payload_too_large")
            #expect(try await client.batch(id).files.isEmpty)
            #expect(TestFiles.uploadsLeft(in: context).isEmpty)
        }
    }

    @Test func aFullQueueRefusesTheFileAndLeavesTheBatchAsItWas() async throws {
        var configuration = ServerConfiguration.forTests()
        configuration.workers = 1
        configuration.queueCapacity = 0
        try await withServer(configuration) { client, context in
            let gate = Gate()
            _ = try await context.queue.submit {
                await gate.wait()
                return AnalysisResult(kind: .image, report: Data())
            }
            let id = try await client.createBatch()
            let upload = MultipartUpload(filename: "a.ppm", bytes: TestFiles.smallImage())
            let refused = try await client.upload(upload, to: "batches/\(id)/files")
            await gate.open()
            #expect(refused.status == .serviceUnavailable)
            #expect(refused.apiError?.code == "queue_full")
            #expect(refused.headers.first(name: .retryAfter) != nil)
            #expect(try await client.batch(id).files.isEmpty)
            #expect(TestFiles.uploadsLeft(in: context).isEmpty)
        }
    }
}
