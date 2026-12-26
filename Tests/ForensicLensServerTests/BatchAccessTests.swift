import Foundation
import Testing
import Vapor
import VaporTesting
@testable import ForensicLensServer

/// Who may use the batch endpoints.
@Suite struct BatchAccessTests {
    @Test func everyBatchEndpointNeedsTheKey() async throws {
        var configuration = ServerConfiguration.forTests()
        configuration.apiKey = "s3cret-key"
        try await withServer(configuration) { client, _ in
            let key: HTTPHeaders = ["X-API-Key": "s3cret-key"]
            let id = try await client.createBatch(headers: key)
            let file = UUID()
            let requests: [(HTTPMethod, String)] = [
                (.GET, "batches"), (.POST, "batches"), (.GET, "batches/\(id)"), (.POST, "batches/\(id)/files"),
                (.GET, "batches/\(id)/files/\(file)/report"), (.PUT, "batches/\(id)/files/\(file)/review"),
                (.GET, "batches/\(id)/export"), (.GET, "batches/\(id)/export?format=csv"),
            ]
            for (method, path) in requests {
                for headers: HTTPHeaders in [[:], ["X-API-Key": "wrong"]] {
                    let response = try await client.sendRequest(method, path, headers: headers)
                    #expect(response.status == .unauthorized, "\(method) \(path)")
                    #expect(response.apiError?.code == "unauthorized")
                }
            }
            #expect(try await client.sendRequest(.GET, "batches/\(id)", headers: key).status == .ok)
        }
    }

    @Test func thePageOpensWithoutTheKeyAndHoldsNoData() async throws {
        var configuration = ServerConfiguration.forTests()
        configuration.apiKey = "s3cret-key"
        try await withServer(configuration) { client, _ in
            let page = try await client.sendRequest(.GET, "dashboard")
            #expect(page.status == .ok)
            #expect(Data(buffer: page.body) == Data(DashboardAsset.page.bytes))
        }
    }
}
