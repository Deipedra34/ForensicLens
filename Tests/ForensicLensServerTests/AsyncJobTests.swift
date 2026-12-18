import Foundation
import ForensicLens
import ImageDecoding
import JobQueue
import Testing
import Vapor
import VaporTesting
@testable import ForensicLensServer

/// The asynchronous flow end to end: POST /analyze/async -> GET /jobs/{id}
/// -> GET /jobs/{id}/report, for jobs that complete and jobs that fail,
/// plus polling ids that don't exist.
@Suite struct AsyncJobTests {
    @Test func anImageJobRunsToCompletion() async throws {
        let image = TestFiles.noiseImage(seed: 3)
        try await withServer { client, context in
            let accepted = try await client.upload(MultipartUpload(filename: "photo.ppm", bytes: image), to: "analyze/async")
            #expect(accepted.status == .accepted)
            let job = try accepted.content.decode(JobStatusResponse.self)
            #expect(accepted.headers.first(name: .location) == job.statusURL)
            #expect(job.statusURL == "/jobs/\(job.id.uuidString.lowercased())")
            #expect(job.kind == .image)
            #expect(job.status == .queued || job.status == .running)
            #expect(job.reportURL == nil)

            let finished = try await client.waitForJob(job.statusURL)
            #expect(finished.status == .complete)
            #expect(finished.error == nil)
            #expect(finished.startedAt != nil && finished.finishedAt != nil)
            let reportURL = try #require(finished.reportURL)

            let report = try await client.sendRequest(.GET, reportURL)
            #expect(report.status == .ok)
            #expect(report.headers.first(name: "X-ForensicLens-Media-Kind") == "image")
            let expected = try AnalysisPipeline.encode(ForensicLensEngine(config: .default).run(on: try ImageData.load(image)))
            #expect(Data(buffer: report.body) == expected)
            #expect(TestFiles.uploadsLeft(in: context).isEmpty)
        }
    }

    @Test func aVideoJobFailsWithAClearErrorWithoutFFmpeg() async throws {
        try await withServer(environment: environmentWithoutFFmpeg) { client, context in
            let accepted = try await client.upload(MultipartUpload(filename: "clip.mp4", bytes: TestFiles.mp4Header), to: "analyze/async")
            #expect(accepted.status == .accepted)
            let job = try accepted.content.decode(JobStatusResponse.self)
            #expect(job.kind == .video)

            let finished = try await client.waitForJob(job.statusURL)
            #expect(finished.status == .failed)
            #expect(finished.kind == .video)
            #expect(finished.error?.contains("FFmpeg is not available") == true)
            #expect(finished.reportURL == nil)

            let report = try await client.sendRequest(.GET, job.statusURL + "/report")
            #expect(report.status == .conflict)
            #expect(report.apiError?.code == "job_failed")
            #expect(report.apiError?.message.contains("FFmpeg is not available") == true)
            #expect(TestFiles.uploadsLeft(in: context).isEmpty)
        }
    }

    @Test func anAudioJobIsQueuedAsAudio() async throws {
        try await withServer(environment: environmentWithoutFFmpeg) { client, _ in
            let accepted = try await client.upload(MultipartUpload(filename: "take.wav", bytes: TestFiles.wavHeader), to: "analyze/async")
            let job = try accepted.content.decode(JobStatusResponse.self)
            #expect(job.kind == .audio)
            let finished = try await client.waitForJob(job.statusURL)
            #expect(finished.status == .failed)
        }
    }

    @Test func pollingAJobThatDoesntExist() async throws {
        try await withServer { client, _ in
            for path in ["jobs/\(UUID().uuidString)", "jobs/\(UUID().uuidString)/report", "jobs/not-a-uuid", "jobs/not-a-uuid/report"] {
                let response = try await client.sendRequest(.GET, path)
                #expect(response.status == .notFound, "\(path)")
                #expect(response.apiError?.code == "job_not_found", "\(path)")
            }
        }
    }

    @Test func theReportIsntReadyWhileTheJobWaits() async throws {
        var configuration = ServerConfiguration.forTests()
        configuration.workers = 1
        configuration.queueCapacity = 1
        try await withServer(configuration) { client, context in
            // Hold the only worker.
            let gate = Gate()
            let blocker = try await context.queue.submit {
                await gate.wait()
                return AnalysisResult(kind: .image, report: Data())
            }

            let accepted = try await client.upload(MultipartUpload(filename: "a.ppm", bytes: TestFiles.noiseImage()), to: "analyze/async")
            let job = try accepted.content.decode(JobStatusResponse.self)
            #expect(job.status == .queued)

            let status = try await client.sendRequest(.GET, job.statusURL)
            #expect(try status.content.decode(JobStatusResponse.self).status == .queued)
            #expect(try status.content.decode(JobStatusResponse.self).kind == .image)

            let early = try await client.sendRequest(.GET, job.statusURL + "/report")
            #expect(early.status == .conflict)
            #expect(early.apiError?.code == "job_not_finished")

            await gate.open()
            _ = await context.queue.waitUntilFinished(blocker.id)
            let finished = try await client.waitForJob(job.statusURL)
            #expect(finished.status == .complete)
        }
    }

    @Test func aFullQueueAnswers503WithRetryAfter() async throws {
        var configuration = ServerConfiguration.forTests()
        configuration.workers = 1
        configuration.queueCapacity = 0
        try await withServer(configuration) { client, context in
            let gate = Gate()
            let blocker = try await context.queue.submit {
                await gate.wait()
                return AnalysisResult(kind: .image, report: Data())
            }

            let refused = try await client.upload(MultipartUpload(filename: "a.ppm", bytes: TestFiles.noiseImage()), to: "analyze/async")
            #expect(refused.status == .serviceUnavailable)
            #expect(refused.apiError?.code == "queue_full")
            #expect(refused.headers.first(name: .retryAfter) == String(JobsController.retryAfterSeconds))
            #expect(TestFiles.uploadsLeft(in: context).isEmpty)

            // Synchronous image analysis doesn't use the queue.
            let sync = try await client.upload(MultipartUpload(filename: "a.ppm", bytes: TestFiles.noiseImage()), to: "analyze")
            #expect(sync.status == .ok)

            await gate.open()
            _ = await context.queue.waitUntilFinished(blocker.id)
            let accepted = try await client.upload(MultipartUpload(filename: "a.ppm", bytes: TestFiles.noiseImage()), to: "analyze/async")
            #expect(accepted.status == .accepted)
            let job = try accepted.content.decode(JobStatusResponse.self)
            _ = try await client.waitForJob(job.statusURL)
        }
    }
}
