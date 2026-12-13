import XCTest
@testable import ReportSigning

/// SHA-256 hashing: known answers, determinism, and files read in chunks.
final class FileDigestTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("digest-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    func testKnownAnswers() {
        // FIPS 180-2 test vectors.
        XCTAssertEqual(FileDigest.sha256(of: Data()), "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        XCTAssertEqual(FileDigest.sha256(of: Data("abc".utf8)), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        XCTAssertEqual(FileDigest.sha256(of: Data("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq".utf8)),
                       "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1")
    }

    func testTheSameBytesAlwaysHashTheSame() throws {
        let bytes = Data((0..<10_000).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 7) })
        let first = directory.appendingPathComponent("a.bin")
        let second = directory.appendingPathComponent("b.bin")
        try bytes.write(to: first)
        try bytes.write(to: second)
        let a = try FileDigest.sha256(ofFileAt: first.path)
        let b = try FileDigest.sha256(ofFileAt: second.path)
        XCTAssertEqual(a.digest, b.digest, "same content, different file")
        XCTAssertEqual(try FileDigest.sha256(ofFileAt: first.path).digest, a.digest, "same file, hashed again")
        XCTAssertEqual(a.digest, FileDigest.sha256(of: bytes), "file and in-memory hashing agree")
        XCTAssertEqual(a.size, 10_000)

        var changed = bytes
        changed[5_000] ^= 0x01
        XCTAssertNotEqual(FileDigest.sha256(of: changed), a.digest, "one flipped bit changes the digest")
    }

    func testFilesLargerThanOneChunkHashTheSameAsInMemory() throws {
        let bytes = Data((0..<(FileDigest.chunkSize * 2 + 123)).map { UInt8(truncatingIfNeeded: $0 >> 3) })
        let file = directory.appendingPathComponent("large.bin")
        try bytes.write(to: file)
        let result = try FileDigest.sha256(ofFileAt: file.path)
        XCTAssertEqual(result.digest, FileDigest.sha256(of: bytes))
        XCTAssertEqual(result.size, bytes.count)
    }

    func testMissingFilesAndDirectoriesAreClearErrors() {
        XCTAssertThrowsError(try FileDigest.sha256(ofFileAt: directory.appendingPathComponent("missing").path)) { error in
            guard case .fileUnreadable(_, let reason)? = error as? SigningError else { return XCTFail("\(error)") }
            XCTAssertEqual(reason, "no such file")
        }
        XCTAssertThrowsError(try FileDigest.sha256(ofFileAt: directory.path))
    }

    func testHexIsLowercaseAndZeroPadded() {
        XCTAssertEqual(FileDigest.hex([0x00, 0x0F, 0xA0, 0xFF]), "000fa0ff")
    }
}
