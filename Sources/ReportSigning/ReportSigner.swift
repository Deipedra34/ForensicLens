import Foundation

/// Signs the reports of an analysis: hashes the analyzed file and every
/// report, writes the custody record next to the main report, and writes a
/// detached Ed25519 signature over the record's bytes beside it.
///
/// The reports are hashed as they are on disk after they've been written,
/// so the record covers exactly what a reader will open. Nothing is ever
/// written into the reports themselves.
public struct ReportSigner {
    public let key: SigningPrivateKey
    public let toolName: String
    public let toolVersion: String
    /// The clock `createdAt` is read from (the local system clock, unless a
    /// test supplies another).
    public var clock: () -> Date

    public init(key: SigningPrivateKey, toolName: String = "ForensicLens", toolVersion: String, clock: @escaping () -> Date = Date.init) {
        self.key = key
        self.toolName = toolName
        self.toolVersion = toolVersion
        self.clock = clock
    }

    /// A report file to hash into the record.
    public struct ReportFile: Equatable {
        public let path: String
        /// "report" or "html-report".
        public let role: String
        /// "text", "json", or "html".
        public let format: String

        public init(path: String, role: String, format: String) {
            self.path = path
            self.role = role
            self.format = format
        }
    }

    /// What `sign` wrote.
    public struct SignedRecord: Equatable {
        public let record: CustodyRecord
        public let recordPath: String
        public let signature: CustodySignature
        public let signaturePath: String
    }

    /// Where the custody record of `report` goes.
    public static func recordPath(forReport report: String) -> String {
        report + ".custody.json"
    }

    /// Where the signature of `report`'s custody record goes.
    public static func signaturePath(forReport report: String) -> String {
        report + ".custody.sig"
    }

    /// Where a trusted timestamp token over that signature goes.
    public static func timestampPath(forReport report: String) -> String {
        report + ".custody.tsr"
    }

    /// The custody record for an analysis of `input` that produced `reports`
    /// (the first being the main report, which the record sits next to).
    public func record(input: String, reports: [ReportFile], analysis: CustodyRecord.Analysis) throws -> CustodyRecord {
        guard let main = reports.first else {
            throw SigningError.fileUnreadable(path: input, reason: "there is no report to sign")
        }
        let directory = Self.directory(of: Self.recordPath(forReport: main.path))
        let inputHash = try FileDigest.sha256(ofFileAt: input)
        let artifacts = try reports.map { report -> CustodyRecord.Artifact in
            let hash = try FileDigest.sha256(ofFileAt: report.path)
            let name = Self.name(of: report.path, relativeTo: directory)
            return CustodyRecord.Artifact(role: report.role, format: report.format, file: CustodyRecord.HashedFile(name: name, size: hash.size, sha256: hash.digest))
        }
        return CustodyRecord(
            tool: CustodyRecord.Tool(name: toolName, version: toolVersion),
            createdAt: Self.timestamp(clock()),
            input: CustodyRecord.HashedFile(name: URL(fileURLWithPath: input).lastPathComponent, size: inputHash.size, sha256: inputHash.digest),
            artifacts: artifacts,
            analysis: analysis,
            signer: CustodyRecord.Signer(algorithm: "Ed25519", publicKeyFingerprint: key.publicKey.fingerprint)
        )
    }

    /// Hashes, records, signs, and writes `<main report>.custody.json` and
    /// `<main report>.custody.sig`, replacing any from an earlier run.
    ///
    /// - Parameter timestampAuthority: If given, the signature is also sent
    ///   (as its SHA-256 only) to this RFC 3161 authority, and its token is
    ///   written to `<main report>.custody.tsr`.
    /// - Throws: A `SigningError` if a file can't be read or written, or the
    ///   timestamp authority fails; nothing is left half-signed (the
    ///   signature is written last, after any timestamp has arrived).
    public func sign(input: String, reports: [ReportFile], analysis: CustodyRecord.Analysis, timestampAuthority: TimestampClient? = nil) throws -> SignedRecord {
        let record = try self.record(input: input, reports: reports, analysis: analysis)
        guard let main = reports.first else {
            throw SigningError.fileUnreadable(path: input, reason: "there is no report to sign")
        }
        let recordPath = Self.recordPath(forReport: main.path)
        let signaturePath = Self.signaturePath(forReport: main.path)
        let timestampPath = Self.timestampPath(forReport: main.path)
        let bytes = try record.encoded()
        let signatureBytes = try key.signature(for: bytes)
        var signature = CustodySignature(
            publicKeyFingerprint: key.publicKey.fingerprint,
            recordFile: URL(fileURLWithPath: recordPath).lastPathComponent,
            recordSHA256: FileDigest.sha256(of: bytes),
            signature: signatureBytes
        )
        var token: [UInt8]?
        if let authority = timestampAuthority {
            let imprint = FileDigest.sha256Bytes(of: signatureBytes)
            token = try authority.timestamp(TimestampRequest.random(imprint: imprint)).token
            signature.timestamp = CustodySignature.Timestamp(authority: authority.authority.absoluteString,
                                                             tokenFile: URL(fileURLWithPath: timestampPath).lastPathComponent,
                                                             imprint: FileDigest.hex(imprint))
        }
        // A stale signature or timestamp must never sit next to a new record.
        try? FileManager.default.removeItem(atPath: signaturePath)
        try? FileManager.default.removeItem(atPath: timestampPath)
        try Self.write(bytes, to: recordPath)
        if let token {
            try Self.write(Data(token), to: timestampPath)
        }
        try Self.write(try signature.encoded(), to: signaturePath)
        return SignedRecord(record: record, recordPath: recordPath, signature: signature, signaturePath: signaturePath)
    }

    // MARK: - Helpers

    /// UTC, ISO 8601, to the second: "2026-12-13T19:07:20Z".
    public static func timestamp(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        formatter.timeZone = TimeZone(identifier: "UTC")
        return formatter.string(from: date)
    }

    static func directory(of path: String) -> String {
        URL(fileURLWithPath: path).standardizedFileURL.deletingLastPathComponent().path
    }

    /// `path` relative to `directory` when it's inside it, else its file name.
    static func name(of path: String, relativeTo directory: String) -> String {
        let absolute = URL(fileURLWithPath: path).standardizedFileURL.path
        let prefix = directory.hasSuffix("/") ? directory : directory + "/"
        if absolute.hasPrefix(prefix) {
            return String(absolute.dropFirst(prefix.count))
        }
        return URL(fileURLWithPath: path).lastPathComponent
    }

    static func write(_ data: Data, to path: String) throws {
        do {
            try data.write(to: URL(fileURLWithPath: path), options: .atomic)
        } catch {
            throw SigningError.fileUnwritable(path: path, reason: error.localizedDescription)
        }
    }
}
