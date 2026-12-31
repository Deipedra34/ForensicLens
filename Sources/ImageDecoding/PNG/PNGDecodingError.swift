/// Errors from the pure-Swift PNG decoder and the inflater under it.
public enum PNGDecodingError: Error, Equatable, CustomStringConvertible {
    /// The bytes don't start with the PNG signature.
    case notPNG
    /// The data ends before the image does.
    case truncated
    /// Valid PNG this decoder won't decode, such as an image over the
    /// pixel limit.
    case unsupported(String)
    /// Malformed data: a bad checksum, header field, filter or compressed
    /// stream.
    case corrupt(String)

    public var description: String {
        switch self {
        case .notPNG: return "Not a PNG (no PNG signature)."
        case .truncated: return "The PNG data is truncated."
        case .unsupported(let detail): return "Unsupported PNG: \(detail)."
        case .corrupt(let detail): return "Corrupt PNG data: \(detail)."
        }
    }
}
