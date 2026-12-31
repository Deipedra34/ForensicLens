/// JPEG files, decoded in pure Swift by `JPEGDecoder`.
///
/// Pixels come back in stored orientation, like every other decoder's: an
/// EXIF orientation tag is honored only where regions are drawn for a
/// viewer, so analyzer coordinates always refer to the stored pixels.
struct JPEGPixelDecoder: PixelDecoder {
    func decode(_ data: [UInt8]) throws -> PixelBuffer {
        do {
            return try JPEGDecoder.decode(data)
        } catch let error as JPEGDecodingError {
            throw ImageDecodingError(error)
        }
    }
}

extension ImageDecodingError {
    /// The package-wide error for a `JPEGDecoder` failure.
    init(_ error: JPEGDecodingError) {
        switch error {
        case .notJPEG:
            self = .badMagicNumber
        case .truncated:
            self = .truncatedData
        case .unsupported(let detail):
            self = .unsupportedFormat("JPEG with \(detail)")
        case .corrupt(let detail):
            self = .corruptData(detail)
        }
    }
}
