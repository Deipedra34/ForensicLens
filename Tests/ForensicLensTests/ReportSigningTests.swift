import XCTest
@testable import ReportSigning

/// Signing a report and verifying it: the round trip, and each way
/// verification can fail -- told apart, not one generic failure.
final class ReportSigningTests: XCTestCase {
    private var directory: URL!
    private let key = SigningPrivateKey.generate()
    private let fixedDate = Date(timeIntervalSince1970: 1_797_000_000) // 2026-12-11T14:40:00Z

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("signing-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func file(_ name: String, _ contents: String) throws -> String {
        let path = directory.appendingPathComponent(name).path
        try Data(contents.utf8).write(to: URL(fileURLWithPath: path))
        return path
    }

    private let analysis = CustodyRecord.Analysis(kind: "image", command: "report", detectors: ["clone", "prnu"],
                                                  configuration: .object(["prnu": .object(["blockSize": .number(64), "enabled": .bool(true)])]))

    private func signed() throws -> (input: String, report: String, html: String, result: ReportSigner.SignedRecord) {
        let input = try file("photo.bmp", "pretend image bytes")
        let report = try file("photo-report.txt", "ForensicLens Report\nOverall suspicion score: 12/100\n")
        let html = try file("photo-report.html", "<html>report</html>")
        let signer = ReportSigner(key: key, toolVersion: "3.3.0", clock: { self.fixedDate })
        let result = try signer.sign(input: input, reports: [ReportSigner.ReportFile(path: report, role: "report", format: "text"),
                                                             ReportSigner.ReportFile(path: html, role: "html-report", format: "html")], analysis: analysis)
        return (input, report, html, result)
    }

    // MARK: - Signing

    func testTheRecordNamesEverythingThatWasSigned() throws {
        let (input, report, _, result) = try signed()
        XCTAssertEqual(result.recordPath, report + ".custody.json")
        XCTAssertEqual(result.signaturePath, report + ".custody.sig")
        let record = result.record
        XCTAssertEqual(record.format, "forensiclens-custody/1")
        XCTAssertEqual(record.tool, CustodyRecord.Tool(name: "ForensicLens", version: "3.3.0"))
        XCTAssertEqual(record.createdAt, "2026-12-11T14:40:00Z")
        XCTAssertEqual(record.clock, "local system clock")
        XCTAssertEqual(record.input.name, "photo.bmp", "names only, never local directories")
        XCTAssertEqual(record.input.sha256, try FileDigest.sha256(ofFileAt: input).digest)
        XCTAssertEqual(record.artifacts.map(\.file.name), ["photo-report.txt", "photo-report.html"])
        XCTAssertEqual(record.artifacts.map(\.role), ["report", "html-report"])
        XCTAssertEqual(record.analysis, analysis)
        XCTAssertEqual(record.signer.publicKeyFingerprint, key.publicKey.fingerprint)

        // The report itself is untouched.
        XCTAssertEqual(try String(contentsOfFile: report, encoding: .utf8), "ForensicLens Report\nOverall suspicion score: 12/100\n")
        // The record on disk is readable JSON that decodes to the same record.
        let onDisk = try Data(contentsOf: URL(fileURLWithPath: result.recordPath))
        XCTAssertEqual(try JSONDecoder().decode(CustodyRecord.self, from: onDisk), record)
        XCTAssertTrue(String(decoding: onDisk, as: UTF8.self).contains("\"configuration\" : {"))
    }

    func testTheSameRecordAlwaysEncodesTheSame() throws {
        let record = try signed().result.record
        XCTAssertEqual(try record.encoded(), try record.encoded())
        XCTAssertEqual(try JSONDecoder().decode(CustodyRecord.self, from: record.encoded()).encoded(), try record.encoded())
    }

    // MARK: - Verification

    func testAValidSignatureVerifies() throws {
        let (input, report, _, _) = try signed()
        let result = try ReportVerifier.verify(report: report, publicKey: key.publicKey, input: input)
        XCTAssertEqual(result.status, .valid, "\(result.checks)")
        XCTAssertTrue(result.isValid)
        XCTAssertTrue(result.checks.allSatisfy(\.passed))
        XCTAssertEqual(result.checks.count, 5, "key, signature, two reports, input")
        XCTAssertEqual(result.record?.analysis.detectors, ["clone", "prnu"])
    }

    func testAModifiedReportFails() throws {
        let (_, report, _, _) = try signed()
        try Data("ForensicLens Report\nOverall suspicion score: 2/100\n".utf8).write(to: URL(fileURLWithPath: report))
        let result = try ReportVerifier.verify(report: report, publicKey: key.publicKey)
        XCTAssertEqual(result.status, .reportModified)
        XCTAssertTrue(result.checks.contains { !$0.passed && $0.description.hasPrefix("report photo-report.txt was modified after signing") }, "\(result.checks)")
        XCTAssertNotNil(result.record, "the record itself is still authentic")
    }

    func testAModifiedOrMissingSecondReportFails() throws {
        let (_, report, html, _) = try signed()
        try Data("<html>edited</html>".utf8).write(to: URL(fileURLWithPath: html))
        XCTAssertEqual(try ReportVerifier.verify(report: report, publicKey: key.publicKey).status, .reportModified)
        try FileManager.default.removeItem(atPath: html)
        XCTAssertEqual(try ReportVerifier.verify(report: report, publicKey: key.publicKey).status, .reportMissing)
    }

    func testAWrongPublicKeyFailsAsSuch() throws {
        let (_, report, _, _) = try signed()
        let other = SigningPrivateKey.generate().publicKey
        let result = try ReportVerifier.verify(report: report, publicKey: other)
        XCTAssertEqual(result.status, .wrongKey)
        XCTAssertNil(result.record)
        XCTAssertTrue(result.checks.first?.description.contains(key.publicKey.fingerprint) ?? false)
    }

    func testAnEditedRecordFails() throws {
        let (_, report, _, result) = try signed()
        var text = try String(contentsOfFile: result.recordPath, encoding: .utf8)
        text = text.replacingOccurrences(of: "\"clone\"", with: "\"ela\"")
        try Data(text.utf8).write(to: URL(fileURLWithPath: result.recordPath))
        XCTAssertEqual(try ReportVerifier.verify(report: report, publicKey: key.publicKey).status, .recordModified)
    }

    func testAForgedSignatureFails() throws {
        let (_, report, _, result) = try signed()
        // Someone edits the record and updates its hash in the signature
        // file -- but can't produce a valid signature without the private key.
        var record = try String(contentsOfFile: result.recordPath, encoding: .utf8)
        record = record.replacingOccurrences(of: "\"clone\"", with: "\"ela\"")
        try Data(record.utf8).write(to: URL(fileURLWithPath: result.recordPath))
        let forged = CustodySignature(publicKeyFingerprint: key.publicKey.fingerprint, recordFile: result.signature.recordFile,
                                      recordSHA256: FileDigest.sha256(of: Data(record.utf8)), signature: Data(repeating: 7, count: 64))
        try forged.encoded().write(to: URL(fileURLWithPath: result.signaturePath))
        XCTAssertEqual(try ReportVerifier.verify(report: report, publicKey: key.publicKey).status, .invalidSignature)
    }

    func testTheWrongInputFileFails() throws {
        let (_, report, _, _) = try signed()
        let other = try file("other.bmp", "different image bytes")
        let result = try ReportVerifier.verify(report: report, publicKey: key.publicKey, input: other)
        XCTAssertEqual(result.status, .inputMismatch)
        XCTAssertTrue(result.checks.last?.description.contains("is not the file that was analyzed") ?? false)
    }

    func testMissingOrMalformedSidecarFilesAreClearErrors() throws {
        let (_, report, _, result) = try signed()
        try Data("{\"not\": \"a signature\"}".utf8).write(to: URL(fileURLWithPath: result.signaturePath))
        XCTAssertThrowsError(try ReportVerifier.verify(report: report, publicKey: key.publicKey)) { error in
            guard case .malformedRecord(let path, _)? = error as? SigningError else { return XCTFail("\(error)") }
            XCTAssertEqual(path, result.signaturePath)
        }
        try FileManager.default.removeItem(atPath: result.signaturePath)
        XCTAssertThrowsError(try ReportVerifier.verify(report: report, publicKey: key.publicKey)) { error in
            XCTAssertEqual(error as? SigningError, .fileUnreadable(path: result.signaturePath, reason: "no such file"))
        }
    }

    func testSigningNeedsTheFilesItHashes() throws {
        let report = try file("r.txt", "report")
        let signer = ReportSigner(key: key, toolVersion: "3.3.0")
        XCTAssertThrowsError(try signer.sign(input: directory.appendingPathComponent("missing.bmp").path,
                                             reports: [ReportSigner.ReportFile(path: report, role: "report", format: "text")], analysis: analysis)) { error in
            guard case .fileUnreadable? = error as? SigningError else { return XCTFail("\(error)") }
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: report + ".custody.sig"), "nothing half-signed is left behind")
    }

    func testTimestampsAreUTCAndPathsAreRelative() {
        XCTAssertEqual(ReportSigner.timestamp(Date(timeIntervalSince1970: 0)), "1970-01-01T00:00:00Z")
        XCTAssertEqual(ReportSigner.name(of: "/a/b/reports/x.html", relativeTo: "/a/b"), "reports/x.html")
        XCTAssertEqual(ReportSigner.name(of: "/elsewhere/x.html", relativeTo: "/a/b"), "x.html")
    }
}
