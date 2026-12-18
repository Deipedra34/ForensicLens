import Foundation
import Testing
import Vapor
import VaporTesting
@testable import ForensicLensServer

/// Bad requests to the analyze endpoints: each gets a clear error status
/// and code, never a crash, and leaves no upload behind.
@Suite struct UploadErrorTests {
    @Test(arguments: ["analyze", "analyze/async"])
    func aBodyThatIsntMultipartIsRejected(path: String) async throws {
        try await withServer { client, context in
            var body = ByteBufferAllocator().buffer(capacity: 16)
            body.writeString("{\"file\": 1}")
            let response = try await client.sendRequest(.POST, path, headers: ["Content-Type": "application/json"], body: body)
            #expect(response.status == .badRequest)
            #expect(response.apiError?.code == "bad_request")
            #expect(TestFiles.uploadsLeft(in: context).isEmpty)
        }
    }

    @Test(arguments: ["analyze", "analyze/async"])
    func anEmptyBodyIsRejected(path: String) async throws {
        try await withServer { client, _ in
            let response = try await client.sendRequest(.POST, path)
            #expect(response.status == .badRequest)
            #expect(response.apiError?.code == "bad_request")
        }
    }

    @Test(arguments: ["analyze", "analyze/async"])
    func theFileMustBeInTheFileField(path: String) async throws {
        try await withServer { client, _ in
            let response = try await client.upload(MultipartUpload(field: "image", filename: "a.ppm", bytes: TestFiles.noiseImage()), to: path)
            #expect(response.status == .badRequest)
            #expect(response.apiError?.message.contains("\"file\"") == true)
        }
    }

    @Test(arguments: ["analyze", "analyze/async"])
    func anEmptyFileIsRejected(path: String) async throws {
        try await withServer { client, _ in
            let response = try await client.upload(MultipartUpload(filename: "a.ppm", bytes: []), to: path)
            #expect(response.status == .badRequest)
            #expect(response.apiError?.message == "the uploaded file is empty")
        }
    }

    @Test(arguments: ["analyze", "analyze/async"])
    func anUnrecognizedFormatIsUnsupported(path: String) async throws {
        try await withServer { client, context in
            let response = try await client.upload(MultipartUpload(filename: "notes.txt", bytes: Array("just some text\n".utf8)), to: path)
            #expect(response.status == .unsupportedMediaType)
            #expect(response.apiError?.code == "unsupported_media_type")
            #expect(response.apiError?.message.contains("notes.txt") == true)
            #expect(TestFiles.uploadsLeft(in: context).isEmpty)
        }
    }

    @Test(arguments: [("clip.mp4", TestFiles.mp4Header, "video"), ("take.wav", TestFiles.wavHeader, "audio")])
    func videoAndAudioArePointedAtTheAsyncEndpoint(filename: String, bytes: [UInt8], kind: String) async throws {
        try await withServer { client, context in
            let response = try await client.upload(MultipartUpload(filename: filename, bytes: bytes), to: "analyze")
            #expect(response.status == .unprocessableEntity)
            #expect(response.apiError?.code == "use_async_endpoint")
            #expect(response.apiError?.message.hasPrefix("\(kind) files are analyzed asynchronously") == true)
            #expect(TestFiles.uploadsLeft(in: context).isEmpty)
        }
    }

    @Test(arguments: ["analyze", "analyze/async"])
    func anOversizedUploadIsRefused(path: String) async throws {
        var configuration = ServerConfiguration.forTests()
        configuration.maxUploadBytes = 4096
        try await withServer(configuration) { client, context in
            let response = try await client.upload(MultipartUpload(filename: "big.ppm", bytes: TestFiles.noiseImage(width: 64, height: 64)), to: path)
            #expect(response.status == .payloadTooLarge)
            #expect(response.apiError?.code == "payload_too_large")
            #expect(TestFiles.uploadsLeft(in: context).isEmpty)
        }
    }

    @Test func aRecognizedButBrokenImageFailsClearly() async throws {
        try await withServer { client, _ in
            // A PPM header promising more pixels than follow.
            let truncated = Array("P6\n64 64\n255\n".utf8) + [UInt8](repeating: 9, count: 100)
            let response = try await client.upload(MultipartUpload(filename: "cut.ppm", bytes: truncated), to: "analyze")
            #expect(response.status == .unprocessableEntity)
            #expect(response.apiError?.code == "analysis_failed")
        }
    }

    @Test func wrongMethodsAreNotRouted() async throws {
        try await withServer { client, _ in
            let response = try await client.sendRequest(.GET, "analyze")
            #expect(response.status == .notFound)
            #expect(response.apiError != nil)
        }
    }
}
