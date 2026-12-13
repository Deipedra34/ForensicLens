import Foundation

/// The outcome of checking a signed report.
public struct VerificationReport: Equatable {
    /// The overall verdict: the first thing that failed, or `valid`.
    public enum Status: String, Equatable {
        /// Signed by the given key, and every hashed file is unchanged.
        case valid
        /// The signature was made with a different key than the one given.
        case wrongKey
        /// The custody record was edited after it was signed.
        case recordModified
        /// The record is unchanged as far as the signature file says, but
        /// the signature doesn't verify: the signature file was tampered
        /// with or corrupted.
        case invalidSignature
        /// A report named in the record no longer has the hash it was signed with.
        case reportModified
        /// A report named in the record can't be found.
        case reportMissing
        /// The input file given doesn't match the one that was analyzed.
        case inputMismatch
    }

    /// One thing checked, and how it went.
    public struct Check: Equatable {
        public let passed: Bool
        public let description: String
    }

    public let status: Status
    public let checks: [Check]
    /// The record, once its signature has verified (`nil` before that).
    public let record: CustodyRecord?

    public var isValid: Bool {
        status == .valid
    }
}

/// Checks a report against its custody record and detached signature.
///
/// In order, stopping at the first failure that makes the rest meaningless:
/// 1. the signature was made with the public key given (`wrongKey`);
/// 2. the record's bytes are the ones the signature file names (`recordModified`);
/// 3. the Ed25519 signature over those bytes verifies (`invalidSignature`);
/// 4. every report in the record still has its signed hash (`reportModified`,
///    `reportMissing`), and, if given, so does the analyzed file (`inputMismatch`).
///
/// A trusted timestamp, if the signature file has one, is reported on but
/// doesn't change the verdict; see `TimestampToken`.
public enum ReportVerifier {
    /// Verifies `report` with `publicKey`. The record and signature are
    /// looked for at `<report>.custody.json` and `<report>.custody.sig`
    /// unless given.
    ///
    /// - Throws: `SigningError` when a file is missing or not in the
    ///   expected format -- a problem with the inputs, as opposed to a
    ///   verification that ran and failed.
    public static func verify(report: String, publicKey: SigningPublicKey, recordPath: String? = nil, signaturePath: String? = nil,
                              input: String? = nil) throws -> VerificationReport {
        let recordFile = recordPath ?? ReportSigner.recordPath(forReport: report)
        let signatureFile = signaturePath ?? ReportSigner.signaturePath(forReport: report)
        let signature = try readSignature(signatureFile)
        let recordBytes = try readFile(recordFile)
        var checks: [VerificationReport.Check] = []

        guard signature.publicKeyFingerprint == publicKey.fingerprint else {
            checks.append(.init(passed: false, description: "signed with key \(signature.publicKeyFingerprint), not the key given (\(publicKey.fingerprint))"))
            return VerificationReport(status: .wrongKey, checks: checks, record: nil)
        }
        checks.append(.init(passed: true, description: "signed with the key given (\(publicKey.fingerprint))"))

        let recordHash = FileDigest.sha256(of: recordBytes)
        guard recordHash == signature.recordSHA256 else {
            checks.append(.init(passed: false, description: "the custody record \(recordFile) was changed after it was signed (SHA-256 \(recordHash), signed \(signature.recordSHA256))"))
            return VerificationReport(status: .recordModified, checks: checks, record: nil)
        }
        guard let signatureBytes = signature.signatureBytes, publicKey.isValidSignature(signatureBytes, for: recordBytes) else {
            checks.append(.init(passed: false, description: "the Ed25519 signature in \(signatureFile) does not verify"))
            return VerificationReport(status: .invalidSignature, checks: checks, record: nil)
        }
        checks.append(.init(passed: true, description: "the Ed25519 signature over the custody record verifies"))

        let record: CustodyRecord
        do {
            record = try JSONDecoder().decode(CustodyRecord.self, from: recordBytes)
        } catch {
            throw SigningError.malformedRecord(path: recordFile, reason: "it is signed, but not a custody record this version can read (\(error))")
        }

        // The reports: the first is the one given; the rest sit relative to the record.
        let directory = ReportSigner.directory(of: recordFile)
        var status = VerificationReport.Status.valid
        for (index, artifact) in record.artifacts.enumerated() {
            let path = index == 0 ? report : URL(fileURLWithPath: directory).appendingPathComponent(artifact.file.name).path
            guard FileManager.default.fileExists(atPath: path) else {
                checks.append(.init(passed: false, description: "\(artifact.role) \(artifact.file.name) not found at \(path)"))
                if status == .valid { status = .reportMissing }
                continue
            }
            let hash = try FileDigest.sha256(ofFileAt: path)
            if hash.digest == artifact.file.sha256 {
                checks.append(.init(passed: true, description: "\(artifact.role) \(artifact.file.name) is unchanged (SHA-256 \(hash.digest))"))
            } else {
                checks.append(.init(passed: false, description: "\(artifact.role) \(artifact.file.name) was modified after signing (SHA-256 \(hash.digest), signed \(artifact.file.sha256))"))
                if status == .valid || status == .reportMissing { status = .reportModified }
            }
        }

        if let input {
            let hash = try FileDigest.sha256(ofFileAt: input)
            if hash.digest == record.input.sha256 {
                checks.append(.init(passed: true, description: "\(URL(fileURLWithPath: input).lastPathComponent) is the file that was analyzed (SHA-256 \(hash.digest))"))
            } else {
                checks.append(.init(passed: false, description: "\(URL(fileURLWithPath: input).lastPathComponent) is not the file that was analyzed (SHA-256 \(hash.digest), signed \(record.input.sha256) for \(record.input.name))"))
                if status == .valid { status = .inputMismatch }
            }
        }

        return VerificationReport(status: status, checks: checks, record: record)
    }

    static func readSignature(_ path: String) throws -> CustodySignature {
        let data = try readFile(path)
        let signature: CustodySignature
        do {
            signature = try JSONDecoder().decode(CustodySignature.self, from: data)
        } catch {
            throw SigningError.malformedRecord(path: path, reason: "it isn't a ForensicLens signature file (\(error))")
        }
        guard signature.format == CustodySignature.currentFormat, signature.algorithm == "Ed25519" else {
            throw SigningError.malformedRecord(path: path, reason: "unsupported format \(signature.format) / algorithm \(signature.algorithm)")
        }
        return signature
    }

    static func readFile(_ path: String) throws -> Data {
        guard FileManager.default.fileExists(atPath: path) else {
            throw SigningError.fileUnreadable(path: path, reason: "no such file")
        }
        guard let data = FileManager.default.contents(atPath: path) else {
            throw SigningError.fileUnreadable(path: path, reason: "permission denied")
        }
        return data
    }
}
