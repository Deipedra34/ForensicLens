import Foundation

/// The chain-of-custody record for one analysis: what was analyzed, what
/// reports came out, by which version and configuration, when, and who
/// signed it.
///
/// Written as readable JSON to `<report>.custody.json`; those exact bytes
/// are what the detached signature (`CustodySignature`) signs, so the
/// record can be read by anyone and checked by anyone with the public key.
/// The reports themselves are left untouched: nothing is embedded in them.
public struct CustodyRecord: Codable, Equatable, Sendable {
    public static let currentFormat = "forensiclens-custody/1"

    /// A file named in the record, by name only (no directories, which
    /// would reveal local paths), with its size and SHA-256.
    public struct HashedFile: Codable, Equatable, Sendable {
        public let name: String
        public let size: Int
        public let sha256: String

        public init(name: String, size: Int, sha256: String) {
            self.name = name
            self.size = size
            self.sha256 = sha256
        }
    }

    /// A report produced by the analysis.
    public struct Artifact: Codable, Equatable, Sendable {
        /// "report" for the main report, "html-report" for an HTML report.
        public let role: String
        /// "text", "json", or "html".
        public let format: String
        public let file: HashedFile

        public init(role: String, format: String, file: HashedFile) {
            self.role = role
            self.format = format
            self.file = file
        }
    }

    /// How the analysis was run.
    public struct Analysis: Codable, Equatable, Sendable {
        /// "image", "video", or "audio".
        public let kind: String
        /// The command, e.g. "report" or "clone".
        public let command: String
        /// The detectors whose findings are in the report.
        public let detectors: [String]
        /// The full configuration they ran with.
        public let configuration: JSONValue

        public init(kind: String, command: String, detectors: [String], configuration: JSONValue) {
            self.kind = kind
            self.command = command
            self.detectors = detectors
            self.configuration = configuration
        }
    }

    public struct Tool: Codable, Equatable, Sendable {
        public let name: String
        public let version: String
    }

    public struct Signer: Codable, Equatable, Sendable {
        /// Always "Ed25519".
        public let algorithm: String
        /// `SigningPublicKey.fingerprint` of the signing key.
        public let publicKeyFingerprint: String
    }

    public let format: String
    public let tool: Tool
    /// When the record was made: UTC, ISO 8601, from the local system clock.
    public let createdAt: String
    /// Where `createdAt` came from. Always "local system clock": the signed
    /// record can't contain a trusted timestamp of its own signature, which
    /// is stored next to it instead (see `CustodySignature.timestamp`).
    public let clock: String
    public let input: HashedFile
    public let artifacts: [Artifact]
    public let analysis: Analysis
    public let signer: Signer

    public init(tool: Tool, createdAt: String, input: HashedFile, artifacts: [Artifact], analysis: Analysis, signer: Signer) {
        self.format = Self.currentFormat
        self.tool = tool
        self.createdAt = createdAt
        self.clock = "local system clock"
        self.input = input
        self.artifacts = artifacts
        self.analysis = analysis
        self.signer = signer
    }

    /// The record as written to disk and signed: pretty-printed with sorted
    /// keys, so it reads well and the same record always gives the same bytes.
    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        do {
            return try encoder.encode(self) + Data("\n".utf8)
        } catch {
            throw SigningError.cryptographyFailed("could not encode the custody record: \(error)")
        }
    }
}

/// The detached signature over a custody record's bytes, written to
/// `<report>.custody.sig`.
public struct CustodySignature: Codable, Equatable, Sendable {
    public static let currentFormat = "forensiclens-custody-signature/1"

    /// A trusted timestamp (RFC 3161) over the signature, if one was requested.
    public struct Timestamp: Codable, Equatable, Sendable {
        /// The timestamp authority's URL.
        public let authority: String
        /// The file holding the authority's timestamp token (DER), next to the record.
        public let tokenFile: String
        /// SHA-256 of the signature bytes: what the authority timestamped.
        public let imprint: String

        public init(authority: String, tokenFile: String, imprint: String) {
            self.authority = authority
            self.tokenFile = tokenFile
            self.imprint = imprint
        }
    }

    public let format: String
    /// Always "Ed25519".
    public let algorithm: String
    /// Which key made the signature (`SigningPublicKey.fingerprint`).
    public let publicKeyFingerprint: String
    /// The record file this signs, and the SHA-256 of its bytes.
    public let recordFile: String
    public let recordSHA256: String
    /// The Ed25519 signature over the record file's bytes, in base64.
    public let signature: String
    public var timestamp: Timestamp?

    public init(publicKeyFingerprint: String, recordFile: String, recordSHA256: String, signature: Data, timestamp: Timestamp? = nil) {
        self.format = Self.currentFormat
        self.algorithm = "Ed25519"
        self.publicKeyFingerprint = publicKeyFingerprint
        self.recordFile = recordFile
        self.recordSHA256 = recordSHA256
        self.signature = signature.base64EncodedString()
        self.timestamp = timestamp
    }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        do {
            return try encoder.encode(self) + Data("\n".utf8)
        } catch {
            throw SigningError.cryptographyFailed("could not encode the signature file: \(error)")
        }
    }

    /// The signature's bytes, or `nil` if the base64 is malformed.
    public var signatureBytes: Data? {
        Data(base64Encoded: signature)
    }
}
