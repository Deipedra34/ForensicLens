import Foundation
import Testing
import Vapor
import VaporTesting
@testable import ForensicLensServer

/// Runs `test` against a fully configured server (the same
/// `ForensicLensServer.configure` the executable uses), through Vapor's
/// in-memory client: no port is opened.
func withServer<T>(_ configuration: ServerConfiguration = .forTests(),
                   environment: [String: String] = ProcessInfo.processInfo.environment,
                   _ test: (any TestingApplicationTester, ServerContext) async throws -> T) async throws -> T {
    try await withApp(configure: { app in
        try await ForensicLensServer.configure(app, configuration: configuration, environment: environment)
    }) { app in
        let context = try #require(app.forensicLensContext)
        return try await test(try app.testing(), context)
    }
}

extension ServerConfiguration {
    /// A configuration for tests: the analysis defaults (never the
    /// repository's own forensiclens.yaml), and uploads in a fresh
    /// temporary directory.
    static func forTests() -> ServerConfiguration {
        var configuration = ServerConfiguration()
        configuration.configPath = "/nonexistent/forensiclens.yaml"
        configuration.workDirectory = TestFiles.temporaryDirectory("work").path
        return configuration
    }
}

/// An environment in which FFmpeg can't be found, whatever is installed.
let environmentWithoutFFmpeg = ["FORENSICLENS_FFMPEG_PATH": "/nonexistent/ffmpeg", "PATH": ""]

enum TestFiles {
    static func temporaryDirectory(_ label: String) -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("forensiclens-server-tests-\(label)-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// A small RGB noise image in binary PPM, a format ForensicLens decodes
    /// itself.
    static func noiseImage(width: Int = 96, height: Int = 96, seed: UInt64 = 1) -> [UInt8] {
        var state = seed
        var bytes = Array("P6\n\(width) \(height)\n255\n".utf8)
        for _ in 0..<(width * height * 3) {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            bytes.append(UInt8(truncatingIfNeeded: state >> 56))
        }
        return bytes
    }

    // Both headers are built up one piece at a time: written as a single
    // chain of `+`s, the WAV one is too slow for the compiler on the
    // macos-15 runner
    // to type-check.

    /// The start of an MP4 file: enough to be recognized as a video, not
    /// enough to be decoded.
    static let mp4Header: [UInt8] = {
        var bytes: [UInt8] = [0, 0, 0, 0x18]
        bytes += Array("ftypisom".utf8)
        bytes += [0, 0, 2, 0]
        bytes += Array("isommp41".utf8)
        bytes += [UInt8](repeating: 0, count: 64)
        return bytes
    }()

    /// The start of a WAV file: recognized as audio, not decodable.
    static let wavHeader: [UInt8] = {
        let format: [UInt8] = [16, 0, 0, 0, 1, 0, 1, 0, 0x44, 0xAC, 0, 0, 0x88, 0x58, 1, 0, 2, 0, 16, 0]
        var bytes: [UInt8] = Array("RIFF".utf8)
        bytes += [36, 0, 0, 0]
        bytes += Array("WAVEfmt ".utf8)
        bytes += format
        bytes += Array("data".utf8)
        bytes += [0, 0, 0, 0]
        return bytes
    }()

    /// Files currently in the server's upload directory.
    static func uploadsLeft(in context: ServerContext) -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: context.uploads.directory.path)) ?? []
    }
}

/// A `multipart/form-data` request body with one file field.
struct MultipartUpload {
    var field = "file"
    var filename: String
    var bytes: [UInt8]
    let boundary = "forensiclens-test-\(UUID().uuidString)"

    var headers: HTTPHeaders {
        ["Content-Type": "multipart/form-data; boundary=\(boundary)"]
    }

    var body: ByteBuffer {
        var buffer = ByteBufferAllocator().buffer(capacity: bytes.count + 256)
        buffer.writeString("--\(boundary)\r\n")
        buffer.writeString("Content-Disposition: form-data; name=\"\(field)\"; filename=\"\(filename)\"\r\n")
        buffer.writeString("Content-Type: application/octet-stream\r\n\r\n")
        buffer.writeBytes(bytes)
        buffer.writeString("\r\n--\(boundary)--\r\n")
        return buffer
    }
}

extension TestingApplicationTester {
    /// POSTs `upload` to `path`, with any extra headers.
    func upload(_ upload: MultipartUpload, to path: String, headers extra: HTTPHeaders = [:]) async throws -> TestingHTTPResponse {
        var headers = upload.headers
        headers.add(contentsOf: extra)
        return try await sendRequest(.POST, path, headers: headers, body: upload.body)
    }

    /// Polls a job until it's finished, failing the test if that takes
    /// longer than `timeout` seconds.
    func waitForJob(_ statusPath: String, headers: HTTPHeaders = [:], timeout: TimeInterval = 120) async throws -> JobStatusResponse {
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            let response = try await sendRequest(.GET, statusPath, headers: headers)
            #expect(response.status == .ok)
            let status = try response.content.decode(JobStatusResponse.self)
            if status.status.isFinished { return status }
            guard Date() < deadline else {
                Issue.record("job \(statusPath) still \(status.status.rawValue) after \(timeout)s")
                return status
            }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
    }
}

extension TestingHTTPResponse {
    /// The error body every failure response carries.
    var apiError: ErrorResponse.Detail? {
        try? content.decode(ErrorResponse.self).error
    }
}

/// A gate a test opens to let jobs it submitted finish.
actor Gate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        if isOpen { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func open() {
        isOpen = true
        for waiter in waiters { waiter.resume() }
        waiters.removeAll()
    }
}
