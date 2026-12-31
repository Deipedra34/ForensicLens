import ImageDecoding

extension ImageData {
    /// The decoded pixels `analysis` needs, or the error explaining why
    /// there are none.
    ///
    /// A file can reach the analyzers without pixels: a JPEG whose variant
    /// the decoder doesn't handle (CMYK, 12-bit, arithmetic-coded), a
    /// damaged JPEG, or any JPEG when `decoding.jpegPixels` is off. Its
    /// metadata is still analyzed; each pixel-based analyzer reports that
    /// it couldn't run, and why, instead of a score.
    func requirePixels(for analysis: String) throws -> PixelBuffer {
        if let pixels {
            return pixels
        }
        var detail = "\(analysis) requires decoded pixel data, but this image has none"
        if let reason = pixelDecodingFailure {
            detail += ": " + reason
        }
        if !detail.hasSuffix(".") {
            detail += "."
        }
        throw AnalyzerError.unsupportedInput(detail)
    }
}
