import XCTest
@testable import ReportSigning

/// Ed25519 keys and key files: generation, round trips, and every way a
/// key file can be wrong, each with a clear error rather than a crash.
final class SigningKeyTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("keys-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func path(_ name: String) -> String {
        directory.appendingPathComponent(name).path
    }

    func testKeysSurviveTheirTextFormat() throws {
        let key = SigningPrivateKey.generate()
        let restored = try SigningPrivateKey(armored: key.armored, source: "memory")
        XCTAssertEqual(restored.publicKey, key.publicKey)
        XCTAssertEqual(try SigningPublicKey(armored: key.publicKey.armored, source: "memory"), key.publicKey)
        XCTAssertTrue(key.armored.hasPrefix("-----BEGIN FORENSICLENS ED25519 PRIVATE KEY-----\n"))
        XCTAssertTrue(key.publicKey.armored.hasSuffix("-----END FORENSICLENS ED25519 PUBLIC KEY-----\n"))
        XCTAssertNotEqual(SigningPrivateKey.generate().publicKey, key.publicKey, "every key is new")
    }

    func testFingerprintsNameTheKey() {
        let key = SigningPrivateKey.generate().publicKey
        XCTAssertTrue(key.fingerprint.hasPrefix("SHA256:"))
        XCTAssertEqual(key.fingerprint.count, "SHA256:".count + 64)
        XCTAssertEqual(key.fingerprint, "SHA256:" + FileDigest.sha256(of: key.rawRepresentation))
    }

    func testSignaturesVerifyOnlyForTheirDataAndKey() throws {
        let key = SigningPrivateKey.generate()
        let data = Data("custody record".utf8)
        let signature = try key.signature(for: data)
        XCTAssertEqual(signature.count, 64)
        XCTAssertTrue(key.publicKey.isValidSignature(signature, for: data))
        XCTAssertFalse(key.publicKey.isValidSignature(signature, for: Data("custody recorD".utf8)))
        XCTAssertFalse(SigningPrivateKey.generate().publicKey.isValidSignature(signature, for: data))
        XCTAssertFalse(key.publicKey.isValidSignature(Data(repeating: 0, count: 64), for: data))
        XCTAssertFalse(key.publicKey.isValidSignature(Data(), for: data), "an empty signature is just invalid")
    }

    func testKeypairFilesAreWrittenOnceAndReadBack() throws {
        let written = try KeyFiles.generate(prefix: path("custody"))
        XCTAssertEqual(written.privateKeyPath, path("custody.key"))
        XCTAssertEqual(written.publicKeyPath, path("custody.pub"))
        XCTAssertEqual(try KeyFiles.privateKey(at: written.privateKeyPath).publicKey, written.publicKey)
        XCTAssertEqual(try KeyFiles.publicKey(at: written.publicKeyPath), written.publicKey)

        #if !os(Windows)
        let permissions = try FileManager.default.attributesOfItem(atPath: written.privateKeyPath)[.posixPermissions] as? NSNumber
        XCTAssertEqual(permissions?.intValue, 0o600, "the private key is readable by its owner only")
        #endif

        XCTAssertThrowsError(try KeyFiles.generate(prefix: path("custody"))) { error in
            guard case .fileUnwritable(let file, _)? = error as? SigningError else { return XCTFail("\(error)") }
            XCTAssertEqual(file, self.path("custody.key"), "an existing key is never overwritten")
        }
        XCTAssertEqual(try KeyFiles.publicKey(at: written.publicKeyPath), written.publicKey, "and stays as it was")
    }

    func testTheWrongHalfOfAKeypairIsNamedAsSuch() throws {
        let written = try KeyFiles.generate(prefix: path("pair"))
        XCTAssertThrowsError(try KeyFiles.privateKey(at: written.publicKeyPath)) { error in
            XCTAssertEqual(error as? SigningError, .wrongKeyType(path: written.publicKeyPath, expected: "private key", found: "public key"))
        }
        XCTAssertThrowsError(try KeyFiles.publicKey(at: written.privateKeyPath)) { error in
            XCTAssertEqual(error as? SigningError, .wrongKeyType(path: written.privateKeyPath, expected: "public key", found: "private key"))
        }
    }

    func testMalformedKeyFilesAreClearErrors() throws {
        let cases: [(String, String)] = [
            ("hello", "it doesn't start with a -----BEGIN ...----- line"),
            ("-----BEGIN RSA PRIVATE KEY-----\nAAAA\n-----END RSA PRIVATE KEY-----", "it holds a \"RSA PRIVATE KEY\", not a ForensicLens Ed25519 key"),
            ("-----BEGIN FORENSICLENS ED25519 PRIVATE KEY-----\nAAAA", "the -----END FORENSICLENS ED25519 PRIVATE KEY----- line is missing"),
            ("-----BEGIN FORENSICLENS ED25519 PRIVATE KEY-----\n!!!not base64!!!\n-----END FORENSICLENS ED25519 PRIVATE KEY-----", "the key isn't valid base64"),
            ("-----BEGIN FORENSICLENS ED25519 PRIVATE KEY-----\nAAAA\n-----END FORENSICLENS ED25519 PRIVATE KEY-----", "the key is 3 bytes long instead of 32"),
        ]
        for (index, (text, reason)) in cases.enumerated() {
            let file = path("bad\(index).key")
            try Data(text.utf8).write(to: URL(fileURLWithPath: file))
            XCTAssertThrowsError(try KeyFiles.privateKey(at: file), text) { error in
                XCTAssertEqual(error as? SigningError, .malformedKey(path: file, reason: reason))
                XCTAssertTrue("\(error)".contains("is not a valid ForensicLens key file"), "\(error)")
            }
        }

        XCTAssertThrowsError(try KeyFiles.privateKey(at: path("missing.key"))) { error in
            XCTAssertEqual(error as? SigningError, .fileUnreadable(path: path("missing.key"), reason: "no such file"))
        }
        let binary = path("binary.key")
        try Data([0xFF, 0xFE, 0x00, 0x80]).write(to: URL(fileURLWithPath: binary))
        XCTAssertThrowsError(try KeyFiles.privateKey(at: binary)) { error in
            guard case .malformedKey? = error as? SigningError else { return XCTFail("\(error)") }
        }
    }

    func testSurroundingWhitespaceIsTolerated() throws {
        let key = SigningPrivateKey.generate()
        let padded = "\n\n  " + key.armored.replacingOccurrences(of: "\n", with: "\r\n") + "\n\n"
        XCTAssertEqual(try SigningPrivateKey(armored: padded, source: "memory").publicKey, key.publicKey)
    }
}
