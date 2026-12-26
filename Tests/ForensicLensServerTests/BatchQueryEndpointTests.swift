import BatchReview
import Foundation
import Testing
import Vapor
import VaporTesting
@testable import ForensicLensServer

/// Sorting, filtering and exporting over HTTP.
@Suite struct BatchQueryEndpointTests {
    /// A server with a batch of three files whose results are made up.
    private func withBatch(_ test: @escaping @Sendable (any TestingApplicationTester, String) async throws -> Void) async throws {
        try await withServer { client, context in
            let batch = try await context.batches.createBatch()
            let results: [(String, BatchFileKind, Double?, String)] = [("b.jpg", .image, 90, "clone"), ("a.mp4", .video, 30, "gop"), ("c.wav", .audio, nil, "audiosplice")]
            for (name, kind, score, detector) in results {
                let file = BatchFile(name: name, kind: kind, size: 1, submittedAt: Date())
                try await context.batches.add(file, to: batch.id)
                let result = DetectorResult(id: detector, name: detector, status: score == nil ? .notApplicable : .flagged, score: score ?? 0)
                await context.batches.complete(file.id, in: batch.id, summary: AnalysisSummary(score: score, verdict: "v", detectors: [result]), report: Data(#"{"kept":1.5}"#.utf8))
            }
            try await test(client, batch.id.uuidString.lowercased())
        }
    }

    @Test func parametersSortAndFilter() async throws {
        try await withBatch { client, id in
            #expect(try await client.batch(id).files.map(\.name) == ["b.jpg", "a.mp4", "c.wav"])
            #expect(try await client.batch(id, query: "sort=name&order=asc").files.map(\.name) == ["a.mp4", "b.jpg", "c.wav"])
            #expect(try await client.batch(id, query: "kind=video").files.map(\.name) == ["a.mp4"])
            #expect(try await client.batch(id, query: "minScore=50&maxScore=100").files.map(\.name) == ["b.jpg"])
            #expect(try await client.batch(id, query: "detector=audiosplice").files.isEmpty)
            // Filtering hides files, not the batch's own numbers.
            let filtered = try await client.batch(id, query: "detector=gop")
            #expect(filtered.files.count == 1)
            #expect(filtered.batch.fileCount == 3)
            #expect(filtered.detectors.count == 3)
        }
    }

    @Test func badParametersAndUnknownBatchesAreClearErrors() async throws {
        try await withBatch { client, id in
            for query in ["sort=size", "order=up", "kind=text", "minScore=x", "minScore=60&maxScore=40"] {
                let response = try await client.sendRequest(.GET, "batches/\(id)?\(query)")
                #expect(response.status == .badRequest, "\(query)")
                #expect(response.apiError?.code == "bad_request")
            }
            #expect(try await client.sendRequest(.GET, "batches/\(id)/export?format=xml").status == .badRequest)
            for unknown in [UUID().uuidString, "nonsense"] {
                let response = try await client.sendRequest(.GET, "batches/\(unknown)")
                #expect(response.status == .notFound)
                #expect(response.apiError?.code == "batch_not_found")
            }
        }
    }

    @Test func exportsAreDownloadsWithEveryFile() async throws {
        try await withBatch { client, id in
            let csv = try await client.sendRequest(.GET, "batches/\(id)/export?format=csv")
            #expect(csv.headers.contentType?.subType == "csv")
            #expect(csv.headers.first(name: .contentDisposition)?.hasPrefix("attachment") == true)
            let rows = String(buffer: csv.body).components(separatedBy: "\r\n")
            #expect(rows.dropFirst().prefix(3).map { $0.prefix(7) } == ["\"a.mp4\"", "\"b.jpg\"", "\"c.wav\""])

            let json = try await client.sendRequest(.GET, "batches/\(id)/export")
            #expect(json.headers.contentType == .json)
            let text = String(buffer: json.body)
            #expect(text.components(separatedBy: #""kept" : 1.5"#).count == 4)
            #expect(text.contains("supporting signals, not verdicts"))
        }
    }
}
