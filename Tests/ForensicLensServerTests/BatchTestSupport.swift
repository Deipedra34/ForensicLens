import BatchReview
import Foundation
import Testing
import Vapor
import VaporTesting
@testable import ForensicLensServer

extension TestingApplicationTester {
    /// Starts a batch and returns its id.
    func createBatch(headers: HTTPHeaders = [:]) async throws -> String {
        let response = try await sendRequest(.POST, "batches", headers: headers)
        #expect(response.status == .created)
        let id = try response.content.decode(BatchResponse.self).batch.id.uuidString.lowercased()
        #expect(response.headers.first(name: .location) == "/batches/\(id)")
        return id
    }

    /// Adds a file to a batch, which is expected to work.
    @discardableResult
    func addFile(_ filename: String, _ bytes: [UInt8], to batch: String) async throws -> BatchFileResponse {
        let response = try await upload(MultipartUpload(filename: filename, bytes: bytes), to: "batches/\(batch)/files")
        #expect(response.status == .accepted)
        return try response.content.decode(BatchFileResponse.self)
    }

    func batch(_ id: String, query: String = "") async throws -> BatchResponse {
        let response = try await sendRequest(.GET, "batches/\(id)?\(query)")
        #expect(response.status == .ok)
        return try response.content.decode(BatchResponse.self)
    }

    /// Polls a batch until none of its files is waiting or being analyzed.
    func waitForBatch(_ id: String, query: String = "", timeout: TimeInterval = 180) async throws -> BatchResponse {
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            let batch = try await batch(id, query: query)
            if batch.batch.finishedCount == batch.batch.fileCount { return batch }
            guard Date() < deadline else {
                Issue.record("batch \(id) still unfinished after \(timeout)s")
                return batch
            }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    /// Records a decision about a file.
    func review(_ file: UUID, in batch: String, json: String, headers extra: HTTPHeaders = [:]) async throws -> TestingHTTPResponse {
        var headers: HTTPHeaders = ["Content-Type": "application/json"]
        headers.add(contentsOf: extra)
        return try await sendRequest(.PUT, "batches/\(batch)/files/\(file.uuidString)/review", headers: headers, body: ByteBuffer(string: json))
    }
}

extension TestFiles {
    /// Small enough to be analyzed quickly in a debug build.
    static func smallImage(seed: UInt64 = 1) -> [UInt8] {
        noiseImage(width: 24, height: 24, seed: seed)
    }

    /// An image whose header promises more pixels than there are.
    static let corruptImage = [UInt8]("P6\n64 64\n255\nshort".utf8)
}
