import Foundation
import Testing
import Vapor
import VaporTesting
@testable import ForensicLensServer

/// `GET /health`, and the optional API key in front of everything else.
@Suite struct HealthAndAccessTests {
    @Test func healthReportsTheVersionAndQueue() async throws {
        var configuration = ServerConfiguration.forTests()
        configuration.workers = 3
        configuration.queueCapacity = 7
        try await withServer(configuration) { client, _ in
            let response = try await client.sendRequest(.GET, "health")
            #expect(response.status == .ok)
            let health = try response.content.decode(HealthResponse.self)
            #expect(health.status == "ok")
            #expect(!health.version.isEmpty)
            #expect(health.queue.workerCount == 3)
            #expect(health.queue.capacity == 7)
            #expect(health.queue.queued == 0)
        }
    }

    @Test func withoutAKeyConfiguredNoHeaderIsNeeded() async throws {
        try await withServer { client, _ in
            let response = try await client.upload(MultipartUpload(filename: "a.ppm", bytes: TestFiles.noiseImage()), to: "analyze")
            #expect(response.status == .ok)
        }
    }

    @Test func aConfiguredKeyIsRequired() async throws {
        var configuration = ServerConfiguration.forTests()
        configuration.apiKey = "s3cret-key"
        try await withServer(configuration) { client, _ in
            let upload = MultipartUpload(filename: "a.ppm", bytes: TestFiles.noiseImage())

            let missing = try await client.upload(upload, to: "analyze")
            #expect(missing.status == .unauthorized)
            #expect(missing.apiError?.code == "unauthorized")

            let wrong = try await client.upload(upload, to: "analyze", headers: ["X-API-Key": "s3cret-kez"])
            #expect(wrong.status == .unauthorized)

            let prefix = try await client.upload(upload, to: "analyze", headers: ["X-API-Key": "s3cret"])
            #expect(prefix.status == .unauthorized)

            let jobs = try await client.sendRequest(.GET, "jobs/\(UUID().uuidString)")
            #expect(jobs.status == .unauthorized)

            let right = try await client.upload(upload, to: "analyze", headers: ["X-API-Key": "s3cret-key"])
            #expect(right.status == .ok)
        }
    }

    @Test func healthStaysOpenWithAKey() async throws {
        var configuration = ServerConfiguration.forTests()
        configuration.apiKey = "s3cret-key"
        try await withServer(configuration) { client, _ in
            let response = try await client.sendRequest(.GET, "health")
            #expect(response.status == .ok)
        }
    }

    @Test func keyComparison() {
        #expect(APIKeyMiddleware.constantTimeEquals("abc", "abc"))
        #expect(APIKeyMiddleware.constantTimeEquals("", ""))
        #expect(!APIKeyMiddleware.constantTimeEquals("abc", "abd"))
        #expect(!APIKeyMiddleware.constantTimeEquals("abc", "abcd"))
        #expect(!APIKeyMiddleware.constantTimeEquals("abc", ""))
        #expect(!APIKeyMiddleware.constantTimeEquals("", "a"))
    }

    @Test func unknownRoutesGetTheErrorShape() async throws {
        try await withServer { client, _ in
            let response = try await client.sendRequest(.GET, "nothing/here")
            #expect(response.status == .notFound)
            #expect(response.apiError?.code == "not_found")
        }
    }
}
