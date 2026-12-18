import Foundation
import Testing
import Vapor
import VaporTesting
@testable import ForensicLensServer

/// What the server keeps: by default, nothing past a finished job's TTL
/// (and uploads not past their analysis); with --persist-dir, every upload
/// and report, filed by id.
@Suite struct RetentionTests {
    @Test func finishedJobsExpireAfterTheTTL() async throws {
        var configuration = ServerConfiguration.forTests()
        configuration.reportTTL = 60
        try await withServer(configuration) { client, context in
            let accepted = try await client.upload(MultipartUpload(filename: "a.ppm", bytes: TestFiles.noiseImage()), to: "analyze/async")
            let job = try accepted.content.decode(JobStatusResponse.self)
            let finished = try await client.waitForJob(job.statusURL)
            let finishedAt = try #require(finished.finishedAt)

            #expect(await context.purgeExpiredJobs(now: finishedAt.addingTimeInterval(59)).isEmpty)
            let stillThere = try await client.sendRequest(.GET, job.statusURL + "/report")
            #expect(stillThere.status == .ok)

            #expect(await context.purgeExpiredJobs(now: finishedAt.addingTimeInterval(61)) == [job.id])
            let status = try await client.sendRequest(.GET, job.statusURL)
            #expect(status.status == .notFound)
            #expect(status.apiError?.code == "job_not_found")
            let report = try await client.sendRequest(.GET, job.statusURL + "/report")
            #expect(report.status == .notFound)
            #expect(await context.jobKinds.kind(for: job.id) == nil)
        }
    }

    @Test func thePurgeIntervalFollowsTheTTL() async throws {
        var configuration = ServerConfiguration.forTests()
        configuration.reportTTL = 5
        try await withServer(configuration) { _, context in
            #expect(context.purgeInterval == 5)
        }
        configuration.reportTTL = 3600
        try await withServer(configuration) { _, context in
            #expect(context.purgeInterval == 30)
        }
    }

    @Test func nothingIsPersistedByDefault() async throws {
        try await withServer { client, context in
            let response = try await client.upload(MultipartUpload(filename: "a.ppm", bytes: TestFiles.noiseImage()), to: "analyze")
            #expect(response.status == .ok)
            #expect(context.persistence == nil)
            #expect(TestFiles.uploadsLeft(in: context).isEmpty)
        }
    }

    @Test func persistenceKeepsSynchronousUploadsAndReports() async throws {
        let persist = TestFiles.temporaryDirectory("persist")
        defer { try? FileManager.default.removeItem(at: persist) }
        var configuration = ServerConfiguration.forTests()
        configuration.persistDirectory = persist.path
        let image = TestFiles.noiseImage()
        try await withServer(configuration) { client, context in
            let response = try await client.upload(MultipartUpload(filename: "photo.PPM", bytes: image), to: "analyze")
            #expect(response.status == .ok)
            let id = try #require(response.headers.first(name: "X-ForensicLens-Persisted-ID"))
            let folder = persist.appendingPathComponent(id)
            #expect(try Data(contentsOf: folder.appendingPathComponent("upload.ppm")) == Data(image))
            #expect(try Data(contentsOf: folder.appendingPathComponent("report.json")) == Data(buffer: response.body))
            #expect(TestFiles.uploadsLeft(in: context).isEmpty)
        }
    }

    @Test func persistenceFilesAsyncReportsByJobID() async throws {
        let persist = TestFiles.temporaryDirectory("persist")
        defer { try? FileManager.default.removeItem(at: persist) }
        var configuration = ServerConfiguration.forTests()
        configuration.persistDirectory = persist.path
        configuration.reportTTL = 1
        try await withServer(configuration) { client, context in
            let accepted = try await client.upload(MultipartUpload(filename: "a.ppm", bytes: TestFiles.noiseImage()), to: "analyze/async")
            let job = try accepted.content.decode(JobStatusResponse.self)
            let finished = try await client.waitForJob(job.statusURL)
            #expect(finished.status == .complete)
            let report = try await client.sendRequest(.GET, job.statusURL + "/report")

            let folder = persist.appendingPathComponent(job.id.uuidString.lowercased())
            #expect(try Data(contentsOf: folder.appendingPathComponent("report.json")) == Data(buffer: report.body))

            // The job expires; the persisted copy doesn't.
            await context.purgeExpiredJobs(now: Date().addingTimeInterval(10))
            #expect(try await client.sendRequest(.GET, job.statusURL).status == .notFound)
            #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent("report.json").path))
        }
    }

    // Root writes through permissions, so the setup can't fail a write there.
    @Test(.enabled(if: getuid() != 0, "running as root"))
    func aFailedPersistFailsTheJob() async throws {
        let persist = TestFiles.temporaryDirectory("persist")
        defer { try? FileManager.default.removeItem(at: persist) }
        var configuration = ServerConfiguration.forTests()
        configuration.persistDirectory = persist.path
        try await withServer(configuration) { client, _ in
            // Make the persistence directory unwritable after startup.
            try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: persist.path)
            defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: persist.path) }

            let accepted = try await client.upload(MultipartUpload(filename: "a.ppm", bytes: TestFiles.noiseImage()), to: "analyze/async")
            let job = try accepted.content.decode(JobStatusResponse.self)
            let finished = try await client.waitForJob(job.statusURL)
            #expect(finished.status == .failed)
            #expect(finished.error?.contains("persistence directory") == true)

            let sync = try await client.upload(MultipartUpload(filename: "a.ppm", bytes: TestFiles.noiseImage()), to: "analyze")
            #expect(sync.status == .internalServerError)
            #expect(sync.apiError?.code == "persistence_failed")
        }
    }

    @Test func shutdownRemovesTheUploadDirectory() async throws {
        var uploadDirectory: URL?
        try await withServer { _, context in
            uploadDirectory = context.uploads.directory
            #expect(FileManager.default.fileExists(atPath: context.uploads.directory.path))
        }
        let directory = try #require(uploadDirectory)
        #expect(!FileManager.default.fileExists(atPath: directory.path))
    }
}
