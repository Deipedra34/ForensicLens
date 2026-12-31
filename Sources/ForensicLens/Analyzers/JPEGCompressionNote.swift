import ImageDecoding

/// A sentence for the "not assessed" results of checks whose traces JPEG
/// compression weakens (sensor noise, demosaicing): it names the quality
/// the file was saved at, estimated from its quantization table (see
/// `JPEGQuality`), so a reader can tell "the camera left no trace" from
/// "the compression took it away". Empty for other formats.
enum JPEGCompressionNote {
    static func sentence(for image: ImageData, traces: String) -> String {
        guard let estimate = image.jpegQualityEstimate else { return "" }
        let quality = estimate.isStandardTable ? "\(estimate.quality)" : "about \(estimate.quality)"
        return " This JPEG was saved at quality \(quality) (estimated from its quantization table), and JPEG compression weakens \(traces) on its own."
    }
}
