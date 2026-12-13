import XCTest
import ForensicLens
import ImageDecoding
@testable import ReportSigning
@testable import forensiclens_cli

/// Signing and verifying reports from the command line: generate-keypair,
/// --sign-with on image (and, with FFmpeg, audio) reports, verify-report's
/// verdicts and exit codes, and clear errors for every misuse.
final class SigningCLITests: XCTestCase {
    private var directory: URL!
    private var config: String!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("signing-cli-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        config = directory.appendingPathComponent("missing.yaml").path
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func path(_ name: String) -> String {
        directory.appendingPathComponent(name).path
    }

    private func image() throws -> String {
        let file = path("photo.ppm")
        try Data(ImageEncoder.encodePPM(Fixtures.noiseBuffer(width: 48, height: 48, seed: 5))).write(to: URL(fileURLWithPath: file))
        return file
    }

    private func run(_ arguments: [String]) async -> Int32 {
        await CLI.run(arguments: ["forensiclens-cli"] + arguments)
    }

    private func keypair(_ name: String = "custody") async throws -> (key: String, pub: String) {
        let status = await run(["generate-keypair", path(name)])
        XCTAssertEqual(status, 0)
        return (path(name + ".key"), path(name + ".pub"))
    }

    // MARK: - Keys

    func testGenerateKeypairWritesBothHalvesOnce() async throws {
        let keys = try await keypair()
        XCTAssertNoThrow(try KeyFiles.privateKey(at: keys.key))
        XCTAssertNoThrow(try KeyFiles.publicKey(at: keys.pub))
        let again = await run(["generate-keypair", path("custody")])
        XCTAssertEqual(again, 1, "an existing key is never overwritten")
        let missing = await run(["generate-keypair"])
        XCTAssertEqual(missing, 1)
    }

    // MARK: - Signing and verifying

    func testASignedImageReportVerifies() async throws {
        let keys = try await keypair()
        let photo = try image()
        let report = path("photo-report.txt")
        let html = path("photo-report.html")
        let signed = await run(["clone", photo, "--output", report, "--html-report", html, "--sign-with", keys.key, "--config", config])
        XCTAssertEqual(signed, 0)

        let text = try String(contentsOfFile: report, encoding: .utf8)
        XCTAssertTrue(text.hasPrefix("ForensicLens Report"), "the report itself stays plain")
        XCTAssertFalse(text.contains("custody"))
        let record = try JSONDecoder().decode(CustodyRecord.self, from: Data(contentsOf: URL(fileURLWithPath: report + ".custody.json")))
        XCTAssertEqual(record.analysis.kind, "image")
        XCTAssertEqual(record.analysis.command, "clone")
        XCTAssertEqual(record.analysis.detectors, ["clone"])
        XCTAssertEqual(record.artifacts.map(\.role), ["report", "html-report"])
        XCTAssertEqual(record.input.name, "photo.ppm")
        XCTAssertEqual(record.tool.version, ForensicLensVersion.current)
        guard case .object(let configuration) = record.analysis.configuration else { return XCTFail("no configuration recorded") }
        XCTAssertNotNil(configuration["cloneDetection"], "the configuration the detectors ran with")

        let verified = await run(["verify-report", report, "--public-key", keys.pub, "--input", photo])
        XCTAssertEqual(verified, 0)
    }

    func testVerificationFailuresHaveTheirOwnExitCode() async throws {
        let keys = try await keypair()
        let other = try await keypair("other")
        let photo = try image()
        let report = path("report.json")
        let signed = await run(["report", photo, "--json", "--output", report, "--sign-with", keys.key, "--config", config])
        XCTAssertEqual(signed, 0)
        XCTAssertEqual(try JSONDecoder().decode(CustodyRecord.self, from: Data(contentsOf: URL(fileURLWithPath: report + ".custody.json"))).artifacts.first?.format, "json")

        let wrongKey = await run(["verify-report", report, "--public-key", other.pub])
        XCTAssertEqual(wrongKey, SigningCommands.verificationFailedExitCode)
        let otherInput = path("other.ppm")
        try Data(ImageEncoder.encodePPM(Fixtures.noiseBuffer(width: 48, height: 48, seed: 6))).write(to: URL(fileURLWithPath: otherInput))
        let wrongInput = await run(["verify-report", report, "--public-key", keys.pub, "--input", otherInput])
        XCTAssertEqual(wrongInput, SigningCommands.verificationFailedExitCode)

        var text = try String(contentsOfFile: report, encoding: .utf8)
        text = text.replacingOccurrences(of: "\"overallScore\"", with: "\"overallScore\" ")
        try Data(text.utf8).write(to: URL(fileURLWithPath: report))
        let modified = await run(["verify-report", report, "--public-key", keys.pub])
        XCTAssertEqual(modified, SigningCommands.verificationFailedExitCode, "even a single added space")

        let noKey = await run(["verify-report", report])
        XCTAssertEqual(noKey, 1, "a usage error, not a failed verification")
        let privateAsPublic = await run(["verify-report", report, "--public-key", keys.key])
        XCTAssertEqual(privateAsPublic, 1)
    }

    func testEveryVerdictReadsDifferently() {
        let statuses: [VerificationReport.Status] = [.valid, .wrongKey, .recordModified, .invalidSignature, .reportModified, .reportMissing, .inputMismatch, .timestampInvalid]
        let headlines = statuses.map(SigningCommands.headline)
        XCTAssertEqual(Set(headlines).count, statuses.count)
        XCTAssertTrue(headlines[0].hasPrefix("PASSED"))
        XCTAssertTrue(headlines.dropFirst().allSatisfy { $0.hasPrefix("FAILED (") })
        XCTAssertTrue(SigningCommands.headline(.reportModified).contains("hash mismatch"))
        XCTAssertTrue(SigningCommands.headline(.wrongKey).contains("wrong key"))
        XCTAssertTrue(SigningCommands.headline(.invalidSignature).contains("invalid signature"))
    }

    // MARK: - Misuse

    func testSigningMisuseIsAClearErrorAndProducesNothing() async throws {
        let keys = try await keypair()
        let photo = try image()
        let report = path("r.txt")

        let noOutput = await run(["report", photo, "--sign-with", keys.key, "--config", config])
        XCTAssertEqual(noOutput, 1)

        let badKey = path("bad.key")
        try Data("not a key".utf8).write(to: URL(fileURLWithPath: badKey))
        let malformed = await run(["report", photo, "--output", report, "--sign-with", badKey, "--config", config])
        XCTAssertEqual(malformed, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: report), "the key is checked before anything is analyzed or written")

        let publicAsPrivate = await run(["report", photo, "--output", report, "--sign-with", keys.pub, "--config", config])
        XCTAssertEqual(publicAsPrivate, 1)
        let missingKey = await run(["report", photo, "--output", report, "--sign-with", path("nope.key"), "--config", config])
        XCTAssertEqual(missingKey, 1)

        let timestampAlone = await run(["report", photo, "--output", report, "--timestamp-url", "https://tsa.example", "--config", config])
        XCTAssertEqual(timestampAlone, 1)
        let badURL = await run(["report", photo, "--output", report, "--sign-with", keys.key, "--timestamp-url", "ftp://tsa.example", "--config", config])
        XCTAssertEqual(badURL, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: report + ".custody.sig"))
    }

    func testUnsignedReportsAreUnchanged() async throws {
        let photo = try image()
        let report = path("plain.txt")
        let status = await run(["noiselevel", photo, "--output", report, "--config", config])
        XCTAssertEqual(status, 0)
        XCTAssertTrue(try String(contentsOfFile: report, encoding: .utf8).hasPrefix("ForensicLens Report"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: report + ".custody.json"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: report + ".custody.sig"))
    }

    // MARK: - Audio

    func testAnAudioReportIsSignedToo() async throws {
        let tools = try VideoFixtures.tools()
        let keys = try await keypair()
        let take = directory.appendingPathComponent("take.wav")
        try VideoFixtures.encodeAudio(AudioFixtures.splicedTake(), sampleRate: AudioFixtures.sampleRate, to: take, codec: ["-c:a", "pcm_s16le"], tools: tools)
        let report = path("take-report.txt")
        let signed = await run(["report", take.path, "--output", report, "--sign-with", keys.key, "--config", config,
                                "--ffmpeg", tools.ffmpeg.deletingLastPathComponent().path])
        XCTAssertEqual(signed, 0)
        let record = try JSONDecoder().decode(CustodyRecord.self, from: Data(contentsOf: URL(fileURLWithPath: report + ".custody.json")))
        XCTAssertEqual(record.analysis.kind, "audio")
        XCTAssertEqual(record.analysis.detectors, ["audiosplice", "audiocodec", "audionoise"])
        let verified = await run(["verify-report", report, "--public-key", keys.pub, "--input", take.path])
        XCTAssertEqual(verified, 0)
    }
}
