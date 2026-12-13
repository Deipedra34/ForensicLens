import XCTest
@testable import ReportSigning

/// RFC 3161 trusted timestamps: the request's exact bytes, reading
/// responses and tokens, and how verification treats a token -- all offline,
/// with tokens built here the way an authority lays them out.
final class TrustedTimestampTests: XCTestCase {
    private func hex(_ bytes: [UInt8]) -> String {
        FileDigest.hex(bytes)
    }

    /// A timestamp token with the structure an authority returns (a CMS
    /// ContentInfo wrapping SignedData wrapping TSTInfo), unsigned.
    static func token(imprint: [UInt8], time: String = "20261213190000Z") -> [UInt8] {
        let info = DER.sequence([
            DER.integer(1),
            DER.objectIdentifier([1, 2, 3, 4]),
            DER.sequence([TimestampRequest.sha256Algorithm, DER.octetString(imprint)]),
            DER.integer(42),
            DER.element(DER.generalizedTimeTag, Array(time.utf8)),
        ])
        let encapsulated = DER.sequence([DER.objectIdentifier([1, 2, 840, 113549, 1, 9, 16, 1, 4]), DER.element(DER.contextTag(0), DER.octetString(info))])
        let signedData = DER.sequence([DER.integer(3), DER.element(DER.setTag, []), encapsulated, DER.element(DER.setTag, [])])
        return DER.sequence([DER.objectIdentifier([1, 2, 840, 113549, 1, 7, 2]), DER.element(DER.contextTag(0), signedData)])
    }

    // MARK: - DER

    func testLengthsAndObjectIdentifiersEncodeAsDER() throws {
        XCTAssertEqual(DER.length(5), [0x05])
        XCTAssertEqual(DER.length(200), [0x81, 0xC8])
        XCTAssertEqual(DER.length(300), [0x82, 0x01, 0x2C])
        XCTAssertEqual(hex(DER.objectIdentifier([2, 16, 840, 1, 101, 3, 4, 2, 1])), "0609608648016503040201", "id-sha256")
        XCTAssertEqual(DER.unsignedInteger([0x80]), [0x02, 0x02, 0x00, 0x80], "a leading zero keeps it positive")
        XCTAssertEqual(DER.integer(0), [0x02, 0x01, 0x00])

        let long = DER.octetString([UInt8](repeating: 9, count: 300))
        let node = try DER.parse(long)
        XCTAssertEqual(node.tag, DER.octetStringTag)
        XCTAssertEqual(node.content.count, 300)
        XCTAssertEqual(node.encoded, long)
        XCTAssertThrowsError(try DER.parse(Array(long.dropLast())), "truncated")
        XCTAssertThrowsError(try DER.parse(long + [0]), "trailing bytes")
        XCTAssertThrowsError(try DER.parse([0x30, 0x80, 0x00, 0x00]), "indefinite lengths aren't DER")
    }

    // MARK: - Requests and responses

    func testTheRequestIsTheRFC3161Structure() {
        let request = TimestampRequest(imprint: [UInt8](repeating: 0x11, count: 32), nonce: [1, 2, 3, 4, 5, 6, 7, 8])
        let expected = "3043" + "020101"
            + "3031" + "300d06096086480165030402010500" + "0420" + String(repeating: "11", count: 32)
            + "02080102030405060708" + "0101ff"
        XCTAssertEqual(hex(request.der), expected)
        let random = TimestampRequest.random(imprint: request.imprint)
        XCTAssertEqual(random.nonce.count, 8)
        XCTAssertNotEqual(random.nonce, TimestampRequest.random(imprint: request.imprint).nonce)
    }

    func testGrantedAndRejectedResponsesAreRead() throws {
        let token = Self.token(imprint: [UInt8](repeating: 0xAB, count: 32))
        let granted = DER.sequence([DER.sequence([DER.integer(0)]), token])
        XCTAssertEqual(try TimestampResponse.parse(granted), .granted(token: token))

        let rejected = DER.sequence([DER.sequence([DER.integer(2), DER.sequence([DER.element(DER.utf8StringTag, Array("unsupported algorithm".utf8))])])])
        XCTAssertEqual(try TimestampResponse.parse(rejected), .rejected(status: 2, reason: "unsupported algorithm"))

        XCTAssertThrowsError(try TimestampResponse.parse([0x01, 0x02, 0x03])) { error in
            guard case .timestampFailed? = error as? SigningError else { return XCTFail("\(error)") }
        }
        XCTAssertThrowsError(try TimestampResponse.parse(DER.sequence([DER.sequence([DER.integer(0)])])), "granted without a token")
    }

    func testTheTokensImprintAndTimeAreRead() throws {
        let imprint = (0..<32).map { UInt8($0) }
        let token = try TimestampToken(der: Self.token(imprint: imprint))
        XCTAssertEqual(token.imprint, imprint)
        XCTAssertEqual(token.generalizedTime, "20261213190000Z")
        XCTAssertEqual(token.isoTime, "2026-12-13T19:00:00Z")
        XCTAssertEqual(TimestampToken(imprint: [], generalizedTime: "20261213190000.5Z").isoTime, "20261213190000.5Z", "unusual forms are shown as written")
        XCTAssertThrowsError(try TimestampToken(der: DER.sequence([DER.integer(1)])))
    }

    func testAnUnreachableAuthorityIsAClearError() throws {
        let url = try XCTUnwrap(URL(string: "http://127.0.0.1:9/tsa"))
        XCTAssertThrowsError(try TimestampClient(authority: url, timeout: 5).timestamp(TimestampRequest.random(imprint: [UInt8](repeating: 1, count: 32)))) { error in
            guard case .timestampFailed(let message)? = error as? SigningError else { return XCTFail("\(error)") }
            XCTAssertTrue(message.contains("127.0.0.1"), message)
        }
    }

    // MARK: - Verification

    private func signedReport(in directory: URL) throws -> (report: String, signature: ReportSigner.SignedRecord, key: SigningPrivateKey) {
        let input = directory.appendingPathComponent("photo.bmp")
        let report = directory.appendingPathComponent("report.txt")
        try Data("image".utf8).write(to: input)
        try Data("report".utf8).write(to: report)
        let key = SigningPrivateKey.generate()
        let result = try ReportSigner(key: key, toolVersion: "3.3.0").sign(
            input: input.path, reports: [ReportSigner.ReportFile(path: report.path, role: "report", format: "text")],
            analysis: CustodyRecord.Analysis(kind: "image", command: "report", detectors: ["clone"], configuration: .null))
        return (report.path, result, key)
    }

    /// Adds a timestamp `token` to a signed report's signature file, as signing with an authority would.
    private func attach(_ token: [UInt8], imprint: [UInt8], to signed: ReportSigner.SignedRecord, report: String) throws {
        try Data(token).write(to: URL(fileURLWithPath: ReportSigner.timestampPath(forReport: report)))
        var signature = signed.signature
        signature.timestamp = CustodySignature.Timestamp(authority: "https://tsa.example", tokenFile: "report.txt.custody.tsr", imprint: FileDigest.hex(imprint))
        try signature.encoded().write(to: URL(fileURLWithPath: signed.signaturePath))
    }

    func testATimestampOverTheSignatureIsReportedWithItsTime() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("tsa-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let (report, signed, key) = try signedReport(in: directory)
        let imprint = FileDigest.sha256Bytes(of: try XCTUnwrap(signed.signature.signatureBytes))

        try attach(Self.token(imprint: imprint), imprint: imprint, to: signed, report: report)
        let valid = try ReportVerifier.verify(report: report, publicKey: key.publicKey)
        XCTAssertEqual(valid.status, .valid, "\(valid.checks)")
        XCTAssertTrue(valid.checks.last?.description.hasPrefix("trusted timestamp from https://tsa.example: 2026-12-13T19:00:00Z") ?? false, "\(valid.checks)")

        let other = [UInt8](repeating: 0x55, count: 32)
        try attach(Self.token(imprint: other), imprint: imprint, to: signed, report: report)
        XCTAssertEqual(try ReportVerifier.verify(report: report, publicKey: key.publicKey).status, .timestampInvalid, "a token for another signature")

        try FileManager.default.removeItem(atPath: ReportSigner.timestampPath(forReport: report))
        let missing = try ReportVerifier.verify(report: report, publicKey: key.publicKey)
        XCTAssertEqual(missing.status, .timestampInvalid)
        XCTAssertEqual(missing.checks.last?.description, "the trusted timestamp token report.txt.custody.tsr is missing")
    }
}
