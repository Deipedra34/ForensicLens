/// The single unit of input that flows into every analyzer.
///
/// `ImageData` pairs the decoded `PixelBuffer` with the original file bytes
/// and detected container format. Keeping the raw bytes around matters more
/// than it might look: metadata analysis (EXIF) lives in file headers that
/// sit outside the compressed pixel stream, so `MetadataAnalyzer` reads
/// `rawBytes` directly and never touches pixels at all. Everything else in
/// the package — ELA, clone detection, the scorer, the CLI — only ever
/// looks at `pixels`. Neither side needs to know how the other one works,
/// which is the whole point of funneling all of this through one boundary
/// type.
public struct ImageData: Sendable {
    /// The original, unmodified file bytes as read from disk.
    public let rawBytes: [UInt8]

    /// The decoded pixel grid, if decoding succeeded. This is `nil` when the
    /// container format was recognized but its pixels couldn't be decoded
    /// -- a JPEG variant the decoder doesn't handle, or a damaged JPEG --
    /// which lets metadata-only analysis still proceed against `rawBytes`.
    /// `pixelDecodingFailure` then says why.
    public let pixels: PixelBuffer?

    /// The container format detected from `rawBytes`'s magic number, if any.
    public let format: ImageFormat?

    /// Why `pixels` is `nil`, when decoding was attempted and failed (for
    /// example "Unsupported image format variant: JPEG with CMYK or YCCK
    /// color (four components)"). `nil` whenever pixels were decoded.
    public let pixelDecodingFailure: String?

    public init(rawBytes: [UInt8], pixels: PixelBuffer?, format: ImageFormat?, pixelDecodingFailure: String? = nil) {
        self.rawBytes = rawBytes
        self.pixels = pixels
        self.format = format
        self.pixelDecodingFailure = pixels == nil ? pixelDecodingFailure : nil
    }

    /// Choices for `load`.
    public struct LoadOptions: Equatable, Sendable {
        /// Whether JPEG pixels are decoded. When `false`, a JPEG loads with
        /// `pixels == nil`, for metadata-only analysis.
        public var decodeJPEGPixels: Bool

        public init(decodeJPEGPixels: Bool = true) {
            self.decodeJPEGPixels = decodeJPEGPixels
        }

        public static let `default` = LoadOptions()
    }

    /// The `pixelDecodingFailure` of a JPEG loaded with
    /// `LoadOptions.decodeJPEGPixels` off.
    public static let jpegDecodingDisabled = "JPEG pixel decoding is turned off (decoding.jpegPixels: false), so only metadata is analyzed."

    /// Loads and decodes `rawBytes`, tolerating JPEG pixel-decode failures.
    ///
    /// Format detection and EXIF extraction don't require a successful pixel
    /// decode. A JPEG whose pixels can't be decoded (CMYK, 12-bit, lossless,
    /// arithmetic-coded, or damaged) still carries metadata worth checking,
    /// so that failure surfaces as `pixels == nil`, with the reason in
    /// `pixelDecodingFailure`, rather than as a thrown error -- the same
    /// metadata-only analysis every JPEG got before pixels were decoded.
    /// Other formats throw when their pixels can't be decoded.
    public static func load(_ rawBytes: [UInt8], options: LoadOptions = .default) throws -> ImageData {
        guard let format = ImageFormat.detect(from: rawBytes) else {
            throw ImageDecodingError.badMagicNumber
        }
        if format == .jpeg && !options.decodeJPEGPixels {
            return ImageData(rawBytes: rawBytes, pixels: nil, format: format, pixelDecodingFailure: jpegDecodingDisabled)
        }
        do {
            let pixels = try ImageDecoder.decode(rawBytes, as: format)
            return ImageData(rawBytes: rawBytes, pixels: pixels, format: format)
        } catch let error as ImageDecodingError where format == .jpeg {
            return ImageData(rawBytes: rawBytes, pixels: nil, format: format, pixelDecodingFailure: error.description)
        }
    }
}
