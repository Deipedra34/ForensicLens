import BatchReview
import Foundation
import Testing
import Vapor
import VaporTesting
@testable import ForensicLensServer

/// A file name and a note written to break out of wherever they're shown.
/// The server passes them on as data in JSON, never as a page, and defuses
/// them in CSV. That the page shows them as text is tested in a browser, by
/// scripts/dashboard/browser-test.py.
@Suite struct HostileTextTests {
    static let name = "=HYPERLINK('http:evil.example')<img src=x onerror=alert(1)>.ppm"
    static let note = #"=cmd|'calc'!A1 </script><script>alert("note")</script>"#

    @Test func aHostileNameAndNoteStayText() async throws {
        try await withServer { client, _ in
            let id = try await client.createBatch()
            let file = try await client.addFile(Self.name, TestFiles.smallImage(), to: id)
            #expect(file.name == Self.name)
            _ = try await client.waitForBatch(id)
            let body = String(decoding: try JSONEncoder().encode(["status": "needsAttention", "note": Self.note]), as: UTF8.self)
            #expect(try await client.review(file.id, in: id, json: body).status == .ok)

            let batch = try await client.sendRequest(.GET, "batches/\(id)")
            #expect(batch.headers.contentType == .json)
            #expect(batch.headers.first(name: .xContentTypeOptions) == "nosniff")
            let shown = try batch.content.decode(BatchResponse.self).files.first
            #expect(shown?.name == Self.name)
            #expect(shown?.review.note == Self.note)

            let csv = String(buffer: try await client.sendRequest(.GET, "batches/\(id)/export?format=csv").body)
            #expect(csv.contains("\"'\(Self.name)\""))
            #expect(csv.contains("\"'\(Self.note.replacingOccurrences(of: "\"", with: "\"\""))\""))
            #expect(!csv.contains("\"=") && !csv.contains(",="))
        }
    }

    @Test func hostileNamesNeverReachTheFileSystemOrTheHeaders() async throws {
        try await withServer { client, context in
            let id = try await client.createBatch()
            let file = try await client.addFile("../../etc/pass\u{202E}wd.ppm", TestFiles.smallImage(), to: id)
            #expect(file.name == "passwd.ppm")
            _ = try await client.waitForBatch(id)
            #expect(TestFiles.uploadsLeft(in: context).isEmpty)
            let export = try await client.sendRequest(.GET, "batches/\(id)/export")
            #expect(export.headers.first(name: .contentDisposition) == "attachment; filename=\"forensiclens-batch-\(id.prefix(8)).json\"")
        }
    }
}
