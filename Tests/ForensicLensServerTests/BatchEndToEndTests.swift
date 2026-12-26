import BatchReview
import Foundation
import Testing
import Vapor
import VaporTesting
@testable import ForensicLensServer

/// Batches of several files, through the real queue and pipeline.
@Suite struct BatchEndToEndTests {
    @Test func aMixedBatchReportsEveryFileOnItsOwn() async throws {
        // Without FFmpeg, whatever is installed, so the outcome is the same everywhere.
        try await withServer(environment: environmentWithoutFFmpeg) { client, context in
            let id = try await client.createBatch()
            try await client.addFile("a.ppm", TestFiles.smallImage(), to: id)
            try await client.addFile("clip.mp4", TestFiles.mp4Header, to: id)
            try await client.addFile("voice.wav", TestFiles.wavHeader, to: id)
            let text = try await client.addFile("notes.txt", Array("not media".utf8), to: id)
            #expect(text.status == .failed)
            #expect(text.error?.code == "unsupported_media_type")

            let files = try await client.waitForBatch(id, query: "sort=name&order=asc").files
            #expect(files.map(\.name) == ["a.ppm", "clip.mp4", "notes.txt", "voice.wav"])
            #expect(files.map(\.kind) == [.image, .video, nil, .audio])
            #expect(files.map(\.status) == [.complete, .failed, .failed, .failed])
            #expect(files[1].error?.message.contains("FFmpeg") == true)
            #expect(files.allSatisfy { $0.review == .none })
            #expect(TestFiles.uploadsLeft(in: context).isEmpty)
        }
    }

    @Test func aFilesReportIsTheOneTheJobsEndpointReturns() async throws {
        try await withServer { client, _ in
            let id = try await client.createBatch()
            let file = try await client.addFile("a.ppm", TestFiles.smallImage(), to: id)
            let batch = try await client.waitForBatch(id)
            let fromBatch = try await client.sendRequest(.GET, "batches/\(id)/files/\(file.id)/report")
            let fromJob = try await client.sendRequest(.GET, "jobs/\(file.id)/report")
            #expect(fromBatch.status == .ok)
            #expect(fromBatch.body == fromJob.body)
            #expect(batch.detectors.contains { $0.id == "clone" })
            #expect(batch.files.first?.summary?.detectors.count == batch.detectors.count)
        }
    }
}
