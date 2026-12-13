/// Why a report couldn't be signed or checked.
///
/// Every failure in this module is one of these, with a message that names
/// the file and says what's wrong with it. Nothing here signs anyway, or
/// falls back to something weaker, when a key or record is missing,
/// malformed, or doesn't match: it stops with the error.
public enum SigningError: Error, Equatable, CustomStringConvertible {
    /// A file the operation needs doesn't exist or can't be read.
    case fileUnreadable(path: String, reason: String)
    /// A file couldn't be written (or already exists and won't be overwritten).
    case fileUnwritable(path: String, reason: String)
    /// A key file isn't a well-formed key of the kind expected.
    case malformedKey(path: String, reason: String)
    /// A key file holds the other half of a keypair (a public key where the
    /// private one is needed, or the reverse).
    case wrongKeyType(path: String, expected: String, found: String)
    /// A custody record or signature file isn't in the expected format.
    case malformedRecord(path: String, reason: String)
    /// The cryptography library refused an operation.
    case cryptographyFailed(String)
    /// A timestamp authority couldn't be reached or refused the request.
    case timestampFailed(String)

    public var description: String {
        switch self {
        case .fileUnreadable(let path, let reason):
            return "Could not read \(path): \(reason)"
        case .fileUnwritable(let path, let reason):
            return "Could not write \(path): \(reason)"
        case .malformedKey(let path, let reason):
            return "\(path) is not a valid ForensicLens key file: \(reason)"
        case .wrongKeyType(let path, let expected, let found):
            return "\(path) holds a \(found), but a \(expected) is needed here"
        case .malformedRecord(let path, let reason):
            return "\(path) is not a valid custody record or signature file: \(reason)"
        case .cryptographyFailed(let detail):
            return "Cryptographic operation failed: \(detail)"
        case .timestampFailed(let detail):
            return "Trusted timestamp failed: \(detail)"
        }
    }
}
