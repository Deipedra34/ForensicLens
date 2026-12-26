import Foundation
import Testing
import Vapor
import VaporTesting
@testable import ForensicLensServer

/// What keeps other websites, and hostile text, from using the dashboard.
@Suite struct BrowserProtectionTests {
    @Test(arguments: [
        ["Sec-Fetch-Site": "cross-site"],
        ["Sec-Fetch-Site": "same-site"],
        // The newer header wins over a matching origin.
        ["Sec-Fetch-Site": "cross-site", "Origin": "http://127.0.0.1:8080", "Host": "127.0.0.1:8080"],
        ["Origin": "http://evil.example", "Host": "127.0.0.1:8080"],
        ["Origin": "http://127.0.0.1:9999", "Host": "127.0.0.1:8080"],
        ["Origin": "null", "Host": "127.0.0.1:8080"],
    ] as [HTTPHeaders])
    func crossSiteChangesAreRefused(headers: HTTPHeaders) async throws {
        try await withServer { client, context in
            let id = try await client.createBatch()
            let create = try await client.sendRequest(.POST, "batches", headers: headers)
            #expect(create.status == .forbidden)
            #expect(create.apiError?.code == "cross_site_request")
            let upload = try await client.upload(MultipartUpload(filename: "a.txt", bytes: [1]), to: "batches/\(id)/files", headers: headers)
            #expect(upload.status == .forbidden)
            #expect(try await client.review(UUID(), in: id, json: #"{"status":"cleared"}"#, headers: headers).status == .forbidden)
            #expect(await context.batches.allBatches().count == 1)
            #expect(try await client.batch(id).files.isEmpty)
        }
    }

    @Test(arguments: [
        ["Sec-Fetch-Site": "same-origin"], ["Sec-Fetch-Site": "none"],
        ["Origin": "http://localhost:8080", "Host": "localhost:8080"],
        // Not a browser.
        [:],
    ] as [HTTPHeaders])
    func theDashboardsOwnRequestsAreNot(headers: HTTPHeaders) {
        #expect(CrossSiteRequestMiddleware.isAllowed(method: .POST, headers: headers))
    }

    @Test func onlyExpectedHostNamesAreServedWithoutAKey() async throws {
        let expected = ExpectedHostMiddleware(configuredHost: "Forensics.lan")
        for host in ["localhost", "LOCALHOST:8080", "127.0.0.1:8080", "192.168.1.5", "[::1]:8080", "[::1]", "forensics.lan:80"] {
            #expect(expected.isExpected(host), "\(host)")
        }
        for host in ["evil.example", "evil.example:8080", "127.0.0.1.evil.example", "localhost.evil.example", "", "[evil]:80"] {
            #expect(!expected.isExpected(host), "\(host)")
        }

        try await withServer { client, _ in
            let rebound = try await client.sendRequest(.GET, "batches", headers: ["Host": "evil.example:8080"])
            #expect(rebound.status == .forbidden)
            #expect(rebound.apiError?.code == "host_not_allowed")
        }
        // With a key, the key is what protects it.
        var configuration = ServerConfiguration.forTests()
        configuration.apiKey = "k"
        try await withServer(configuration) { client, _ in
            let proxied = try await client.sendRequest(.GET, "batches", headers: ["Host": "review.example", "X-API-Key": "k"])
            #expect(proxied.status == .ok)
        }
    }
}
