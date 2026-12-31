extension JPEGDecoder {
    /// A component's sampling factors from the frame header (1...4 each).
    public struct SamplingFactors: Equatable, Sendable {
        public let horizontal: Int
        public let vertical: Int

        public init(horizontal: Int, vertical: Int) {
            self.horizontal = horizontal
            self.vertical = vertical
        }
    }

    /// How a JPEG is coded, as its frame header declares: enough to tell a
    /// camera original (baseline 4:2:0, usually) from a re-save through
    /// some other software, without decoding anything.
    public struct Structure: Equatable, Sendable {
        public let width: Int
        public let height: Int
        /// SOF2: coefficients arrive over several scans.
        public let progressive: Bool
        /// One entry per component, in frame order (Y, Cb, Cr for color).
        public let samplingFactors: [SamplingFactors]

        public init(width: Int, height: Int, progressive: Bool, samplingFactors: [SamplingFactors]) {
            self.width = width
            self.height = height
            self.progressive = progressive
            self.samplingFactors = samplingFactors
        }

        /// The usual J:a:b name of the chroma subsampling ("4:2:0", ...),
        /// or `nil` for grayscale and for layouts with no common name (the
        /// two chroma components sampled differently, or chroma sampled
        /// more densely than luma).
        public var chromaSubsampling: String? {
            guard samplingFactors.count == 3 else { return nil }
            let luma = samplingFactors[0], cb = samplingFactors[1], cr = samplingFactors[2]
            guard cb == cr, luma.horizontal % cb.horizontal == 0, luma.vertical % cb.vertical == 0 else { return nil }
            switch (luma.horizontal / cb.horizontal, luma.vertical / cb.vertical) {
            case (1, 1): return "4:4:4"
            case (2, 1): return "4:2:2"
            case (2, 2): return "4:2:0"
            case (1, 2): return "4:4:0"
            case (4, 1): return "4:1:1"
            case (4, 2): return "4:1:0"
            default: return nil
            }
        }

        /// The factors as `HxV` per component, "2x2,1x1,1x1" for 4:2:0.
        public var samplingDescription: String {
            samplingFactors.map { "\($0.horizontal)x\($0.vertical)" }.joined(separator: ",")
        }
    }

    /// Reads the headers up to the frame header and describes the coding.
    /// Throws as `decode` would for a variant this decoder doesn't handle
    /// (CMYK, 12-bit, lossless, arithmetic-coded), or a damaged header.
    public static func structure(_ data: [UInt8]) throws -> Structure {
        guard isJPEG(data) else { throw JPEGDecodingError.notJPEG }
        var markers = MarkerReader(data: data, position: 2)
        while let item = try markers.next() {
            if let frame = try readFrame(item.marker, item.segment) {
                return Structure(width: frame.width, height: frame.height, progressive: frame.progressive,
                                 samplingFactors: frame.components.map { SamplingFactors(horizontal: $0.horizontal, vertical: $0.vertical) })
            }
            if item.marker == 0xDA || item.marker == 0xD9 { throw JPEGDecodingError.corrupt("no frame header") }
        }
        throw JPEGDecodingError.truncated
    }
}
