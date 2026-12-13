import Foundation
import Crypto

/// An Ed25519 private key for signing custody records.
///
/// Generation and signing are swift-crypto's (`Curve25519.Signing`); this
/// type only stores, encodes, and decodes the key. Ed25519 was chosen for
/// small keys and signatures (32 and 64 bytes), fast verification, and no
/// parameters to get wrong.
public struct SigningPrivateKey {
    let key: Curve25519.Signing.PrivateKey

    init(key: Curve25519.Signing.PrivateKey) {
        self.key = key
    }

    /// A new random key, from the system's secure random generator.
    public static func generate() -> SigningPrivateKey {
        SigningPrivateKey(key: Curve25519.Signing.PrivateKey())
    }

    /// The matching public key, to give to anyone who should verify.
    public var publicKey: SigningPublicKey {
        SigningPublicKey(key: key.publicKey)
    }

    /// An Ed25519 signature over `data`.
    public func signature(for data: Data) throws -> Data {
        do {
            return try key.signature(for: data)
        } catch {
            throw SigningError.cryptographyFailed("signing failed: \(error)")
        }
    }

    /// The key as text, for a key file (see `KeyArmor`).
    public var armored: String {
        KeyArmor.armor(key.rawRepresentation, label: KeyArmor.privateLabel)
    }

    /// The key in `text` (a key file's contents); `source` names the file in errors.
    ///
    /// - Throws: `SigningError.wrongKeyType` for a public key file, and
    ///   `.malformedKey` for anything else that isn't a valid private key.
    public init(armored text: String, source: String) throws {
        let raw = try KeyArmor.decode(text, expecting: KeyArmor.privateLabel, source: source)
        do {
            key = try Curve25519.Signing.PrivateKey(rawRepresentation: raw)
        } catch {
            throw SigningError.malformedKey(path: source, reason: "the key bytes were rejected (\(error))")
        }
    }
}

/// An Ed25519 public key for verifying custody records.
public struct SigningPublicKey: Equatable {
    let key: Curve25519.Signing.PublicKey

    init(key: Curve25519.Signing.PublicKey) {
        self.key = key
    }

    /// The key's 32 raw bytes.
    public var rawRepresentation: Data {
        key.rawRepresentation
    }

    /// "SHA256:" and the hex SHA-256 of the raw key: how a signature file
    /// names the key that made it, so a verifier given the wrong key can
    /// say so instead of reporting a bad signature.
    public var fingerprint: String {
        "SHA256:" + FileDigest.sha256(of: rawRepresentation)
    }

    /// Whether `signature` is this key's valid Ed25519 signature over `data`.
    public func isValidSignature(_ signature: Data, for data: Data) -> Bool {
        key.isValidSignature(signature, for: data)
    }

    /// The key as text, for a public key file.
    public var armored: String {
        KeyArmor.armor(rawRepresentation, label: KeyArmor.publicLabel)
    }

    /// The key in `text` (a key file's contents); `source` names the file in errors.
    ///
    /// - Throws: `SigningError.wrongKeyType` for a private key file, and
    ///   `.malformedKey` for anything else that isn't a valid public key.
    public init(armored text: String, source: String) throws {
        let raw = try KeyArmor.decode(text, expecting: KeyArmor.publicLabel, source: source)
        do {
            key = try Curve25519.Signing.PublicKey(rawRepresentation: raw)
        } catch {
            throw SigningError.malformedKey(path: source, reason: "the key bytes were rejected (\(error))")
        }
    }

    public static func == (lhs: SigningPublicKey, rhs: SigningPublicKey) -> Bool {
        lhs.rawRepresentation == rhs.rawRepresentation
    }
}

/// The text format of key files: the raw 32-byte key in base64 between
/// labeled BEGIN and END lines, in the style of PEM.
///
/// ```
/// -----BEGIN FORENSICLENS ED25519 PRIVATE KEY-----
/// base64 of the 32 key bytes
/// -----END FORENSICLENS ED25519 PRIVATE KEY-----
/// ```
///
/// The labels keep a private key from being used where a public one is
/// expected, and the reverse; decoding is strict about everything else.
enum KeyArmor {
    static let privateLabel = "FORENSICLENS ED25519 PRIVATE KEY"
    static let publicLabel = "FORENSICLENS ED25519 PUBLIC KEY"
    static let keyLength = 32

    static func armor(_ bytes: Data, label: String) -> String {
        "-----BEGIN \(label)-----\n\(bytes.base64EncodedString())\n-----END \(label)-----\n"
    }

    static func describe(_ label: String) -> String {
        switch label {
        case privateLabel: return "private key"
        case publicLabel: return "public key"
        default: return label.lowercased()
        }
    }

    static func decode(_ text: String, expecting label: String, source: String) throws -> Data {
        let lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard let first = lines.first, first.hasPrefix("-----BEGIN "), first.hasSuffix("-----") else {
            throw SigningError.malformedKey(path: source, reason: "it doesn't start with a -----BEGIN ...----- line")
        }
        let found = String(first.dropFirst("-----BEGIN ".count).dropLast("-----".count))
        guard found == privateLabel || found == publicLabel else {
            throw SigningError.malformedKey(path: source, reason: "it holds a \"\(found)\", not a ForensicLens Ed25519 key")
        }
        guard found == label else {
            throw SigningError.wrongKeyType(path: source, expected: describe(label), found: describe(found))
        }
        guard let endIndex = lines.firstIndex(of: "-----END \(found)-----") else {
            throw SigningError.malformedKey(path: source, reason: "the -----END \(found)----- line is missing")
        }
        let body = lines[1..<endIndex].joined()
        guard let bytes = Data(base64Encoded: body) else {
            throw SigningError.malformedKey(path: source, reason: "the key isn't valid base64")
        }
        guard bytes.count == keyLength else {
            throw SigningError.malformedKey(path: source, reason: "the key is \(bytes.count) bytes long instead of \(keyLength)")
        }
        return bytes
    }
}
