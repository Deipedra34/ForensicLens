/// PNG files, decoded in pure Swift by `PNGDecoder`.
///
/// Like every other decoder, it returns 8-bit samples in stored
/// orientation, with any alpha channel dropped.
struct PNGPixelDecoder: PixelDecoder {
    func decode(_ data: [UInt8]) throws -> PixelBuffer {
        do {
            return try PNGDecoder.decode(data)
        } catch let error as PNGDecodingError {
            throw ImageDecodingError(error)
        }
    }
}

extension ImageDecodingError {
    /// The package-wide error for a `PNGDecoder` failure.
    init(_ error: PNGDecodingError) {
        switch error {
        case .notPNG:
            self = .badMagicNumber
        case .truncated:
            self = .truncatedData
        case .unsupported(let detail):
            self = .unsupportedFormat("PNG with \(detail)")
        case .corrupt(let detail):
            self = .corruptData(detail)
        }
    }
}
