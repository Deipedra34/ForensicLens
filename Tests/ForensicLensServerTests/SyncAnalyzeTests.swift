import Foundation
import ForensicLens
import ImageDecoding
import Testing
import Vapor
import VaporTesting
@testable import ForensicLensServer

/// `POST /analyze` with an image: the report comes back in the response,
/// byte for byte what the engine produces (and the CLI prints with
/// `--json`), and the upload doesn't outlive the request.
@Suite struct SyncAnalyzeTests {
    @Test func anImageIsAnalyzedInTheResponse() async throws {
        let image = TestFiles.noiseImage()
        try await withServer { client, context in
            let response = try await client.upload(MultipartUpload(filename: "photo.ppm", bytes: image), to: "analyze")
            #expect(response.status == .ok)
            #expect(response.headers.contentType == .json)
            #expect(response.headers.first(name: "X-ForensicLens-Media-Kind") == "image")
            #expect(response.headers.first(name: "X-ForensicLens-Persisted-ID") == nil)

            let expected = try AnalysisPipeline.encode(ForensicLensEngine(config: .default).run(on: try ImageData.load(image)))
            #expect(Data(buffer: response.body) == expected)
            #expect(TestFiles.uploadsLeft(in: context).isEmpty)
        }
    }

    /// The decoder reference fixtures, shared with the image tests.
    private func decoderFixture(_ path: String) throws -> [UInt8] {
        let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("DecoderFixtures")
        return [UInt8](try Data(contentsOf: directory.appendingPathComponent(path)))
    }

    @Test func jpegAndPNGAreAnalyzedFromTheirPixels() async throws {
        for (name, path) in [("photo.jpg", "jpeg/color-420-progressive.jpg"), ("screenshot.png", "png/rgba-16-interlaced.png")] {
            let bytes = try decoderFixture(path)
            try await withServer { client, _ in
                let response = try await client.upload(MultipartUpload(filename: name, bytes: bytes), to: "analyze")
                #expect(response.status == .ok, "\(name)")
                let expected = try AnalysisPipeline.encode(ForensicLensEngine(config: .default).run(on: try ImageData.load(bytes)))
                #expect(Data(buffer: response.body) == expected, "\(name)")
                let report = try JSONDecoder().decode(ForensicReport.self, from: Data(buffer: response.body))
                #expect(report.findings.allSatisfy { !$0.summary.hasPrefix("Could not run") }, "\(name)")
            }
        }
    }

    @Test func aJPEGWhosePixelsCantBeDecodedIsStillAnalyzed() async throws {
        try await withServer { client, _ in
            let response = try await client.upload(MultipartUpload(filename: "print.jpg", bytes: try decoderFixture("jpeg/unsupported/cmyk.jpg")), to: "analyze")
            #expect(response.status == .ok)
            let report = try JSONDecoder().decode(ForensicReport.self, from: Data(buffer: response.body))
            let ela = report.findings.first { $0.analyzerID == "ela" }
            #expect(ela?.summary.contains("JPEG with CMYK or YCCK color") == true, "\(ela?.summary ?? "no ELA finding")")
        }
    }

    @Test func theReportIsTheCLIsJSON() async throws {
        try await withServer { client, _ in
            let response = try await client.upload(MultipartUpload(filename: "photo.ppm", bytes: TestFiles.noiseImage(seed: 7)), to: "analyze")
            let object = try JSONSerialization.jsonObject(with: Data(buffer: response.body)) as? [String: Any]
            #expect(object?["findings"] is [Any])
            #expect(object?["confidence"] is [String: Any])
        }
    }

    @Test func theFilenameDoesntMatter() async throws {
        try await withServer { client, _ in
            for name in ["no-extension", "../../etc/passwd", "weird name.PPM", "x.toolongextension"] {
                let response = try await client.upload(MultipartUpload(filename: name, bytes: TestFiles.noiseImage()), to: "analyze")
                #expect(response.status == .ok, "\(name)")
            }
        }
    }

    @Test func requestsAreIndependent() async throws {
        try await withServer { client, context in
            let first = try await client.upload(MultipartUpload(filename: "a.ppm", bytes: TestFiles.noiseImage(seed: 1)), to: "analyze")
            let second = try await client.upload(MultipartUpload(filename: "b.ppm", bytes: TestFiles.noiseImage(seed: 2)), to: "analyze")
            let again = try await client.upload(MultipartUpload(filename: "c.ppm", bytes: TestFiles.noiseImage(seed: 1)), to: "analyze")
            #expect(first.status == .ok && second.status == .ok && again.status == .ok)
            #expect(Data(buffer: first.body) == Data(buffer: again.body))
            #expect(TestFiles.uploadsLeft(in: context).isEmpty)
        }
    }

    @Test func safeExtensionsOnly() {
        #expect(UploadStore.safeExtension(of: "clip.MP4") == "mp4")
        #expect(UploadStore.safeExtension(of: "a.b.webm") == "webm")
        #expect(UploadStore.safeExtension(of: "none") == nil)
        #expect(UploadStore.safeExtension(of: "dot.") == nil)
        #expect(UploadStore.safeExtension(of: "x./../y") == nil)
        #expect(UploadStore.safeExtension(of: "x.abcdefghijk") == nil)
        #expect(UploadStore.safeExtension(of: nil) == nil)
    }
}
