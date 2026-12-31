/// Errors from `JPEGDecoder`.
public enum JPEGDecodingError: Error, Equatable, CustomStringConvertible {
    /// The bytes don't start with a JPEG start-of-image marker.
    case notJPEG
    /// The data ends (or a marker interrupts the entropy-coded data) before
    /// the whole image has been decoded.
    case truncated
    /// A valid JPEG feature this decoder doesn't implement, such as
    /// progressive or arithmetic coding.
    case unsupported(String)
    /// Malformed data: a bad table, an invalid Huffman code, a missing
    /// restart marker.
    case corrupt(String)

    public var description: String {
        switch self {
        case .notJPEG: return "Not a JPEG (no start-of-image marker)."
        case .truncated: return "The JPEG data is truncated."
        case .unsupported(let detail): return "Unsupported JPEG variant: \(detail)."
        case .corrupt(let detail): return "Corrupt JPEG data: \(detail)."
        }
    }
}

/// A small, self-contained JPEG decoder, in pure Swift.
///
/// It handles the JPEGs cameras and phones write for photos and their EXIF
/// thumbnails: baseline and extended sequential DCT (SOF0/SOF1) and
/// progressive DCT (SOF2) with spectral selection and successive
/// approximation, 8-bit samples, Huffman coding, one (grayscale) or three
/// (YCbCr, or RGB per an Adobe marker) components, any integral chroma
/// subsampling, restart markers, and components spread over several scans.
/// Lossless, hierarchical and arithmetic-coded JPEGs, 12-bit samples and
/// CMYK throw `.unsupported`.
/// Anything malformed or cut short throws, rather than returning a
/// half-decoded image that would look like real content. The inverse DCT,
/// chroma upsampling and color conversion follow libjpeg-turbo's defaults,
/// so decoded pixels match what it produces.
///
/// `scale: .eighth` decodes only each 8x8 block's DC coefficient (its mean),
/// skipping every inverse DCT and returning a 1/8-size image. That's the
/// classic fast path for previews: the entropy-coded data still has to be
/// read in full, but the output costs a fraction of a full decode.
///
/// **Not used by `ImageData.load`.** `ImageDecoder` still reports JPEG
/// pixel decoding as not implemented, so the pixel analyzers (ELA, clone,
/// PRNU, CFA, JPEG ghost) keep treating JPEG input as metadata-only.
/// Feeding them decoded JPEG pixels is a separate decision with visible
/// effects on every JPEG's score. Today this decoder serves EXIF thumbnail
/// consistency checking, which needs both the embedded thumbnail and a
/// downscaled copy of the main image.
public enum JPEGDecoder {
    public enum Scale: Sendable {
        case full
        /// One output pixel per 8x8 block (block means, no inverse DCT).
        case eighth
    }

    public enum Output: Sendable {
        /// RGB (three channels), or one channel for a grayscale JPEG.
        case color
        /// One channel: the luminance (`Y`) plane.
        case luminance
    }

    /// The frame header's size and component count.
    public struct FrameInfo: Equatable, Sendable {
        public let width: Int
        public let height: Int
        public let components: Int

        public init(width: Int, height: Int, components: Int) {
            self.width = width
            self.height = height
            self.components = components
        }
    }

    /// Images larger than this many pixels are refused rather than decoded,
    /// to keep a hostile or corrupt header from requesting gigabytes.
    public static let maximumPixelCount = DecodingLimits.maximumPixelCount

    /// Reads only the headers, up to the frame header.
    public static func frameInfo(_ data: [UInt8]) throws -> FrameInfo {
        guard isJPEG(data) else { throw JPEGDecodingError.notJPEG }
        var markers = MarkerReader(data: data, position: 2)
        while let item = try markers.next() {
            let marker = item.marker, segment = item.segment
            if let frame = try readFrame(marker, segment) {
                return FrameInfo(width: frame.width, height: frame.height, components: frame.components.count)
            }
            if marker == 0xDA || marker == 0xD9 { throw JPEGDecodingError.corrupt("no frame header") }
        }
        throw JPEGDecodingError.truncated
    }

    public static func decode(_ data: [UInt8], scale: Scale = .full, output: Output = .color) throws -> PixelBuffer {
        guard isJPEG(data) else { throw JPEGDecodingError.notJPEG }
        var markers = MarkerReader(data: data, position: 2)
        var tables = Tables()
        var frameDecoder: JPEGFrameDecoder?
        var reachedEnd = false
        var scans = 0
        while let item = try markers.next() {
            let marker = item.marker, segment = item.segment
            if marker == 0xD9 {
                reachedEnd = true
                break
            }
            if let frame = try readFrame(marker, segment) {
                guard frameDecoder == nil else { throw JPEGDecodingError.corrupt("more than one frame header") }
                frameDecoder = JPEGFrameDecoder(frame: frame, scale: scale, output: output)
            } else if marker == 0xDA {
                guard let decoder = frameDecoder else { throw JPEGDecodingError.corrupt("scan before frame header") }
                scans += 1
                guard scans <= DecodingLimits.maximumJPEGScans else {
                    throw JPEGDecodingError.unsupported("more than \(DecodingLimits.maximumJPEGScans) scans")
                }
                let scan = try parseScan(segment, frame: decoder.frame)
                var reader = JPEGBitReader(data: data, position: markers.position)
                try decoder.decodeScan(scan, tables: tables, reader: &reader)
                // Carry on from the marker that ended the scan.
                markers.position = reader.position
            } else {
                try readTables(marker, segment, into: &tables)
            }
        }
        guard let decoder = frameDecoder else {
            throw reachedEnd ? JPEGDecodingError.corrupt("no frame header") : JPEGDecodingError.truncated
        }
        return try decoder.finish(reachedEnd: reachedEnd)
    }

    private static func isJPEG(_ data: [UInt8]) -> Bool {
        data.count >= 4 && data[0] == 0xFF && data[1] == 0xD8
    }

    // MARK: - Headers

    struct Component {
        let id: Int
        let horizontal: Int
        let vertical: Int
        let quantTable: Int
    }

    struct Frame {
        let width: Int
        let height: Int
        let components: [Component]
        /// Coefficients arrive over several scans, band by band and bit by
        /// bit (SOF2).
        let progressive: Bool
    }

    struct ScanComponent {
        /// Index into the frame's components.
        let index: Int
        let dcTable: Int
        let acTable: Int
    }

    struct Scan {
        let components: [ScanComponent]
        /// The band of zigzag positions the scan codes, and the successive
        /// approximation bit positions (all 0...63, 0, 0 for sequential).
        let spectralStart: Int
        let spectralEnd: Int
        let approximationHigh: Int
        let approximationLow: Int
    }

    /// The tables and settings in force at a point in the marker stream.
    struct Tables {
        var quantTables: [Int: [Int]] = [:]
        var dcTables: [Int: JPEGHuffmanTable] = [:]
        var acTables: [Int: JPEGHuffmanTable] = [:]
        var restartInterval = 0
        var adobeTransform: Int?
        var sawJFIF = false
    }

    /// Walks the marker segments of a JPEG, from table to table and scan
    /// to scan.
    struct MarkerReader {
        let data: [UInt8]
        var position: Int

        /// The next marker and its segment (empty for markers that have
        /// none), or nil once the data runs out.
        mutating func next() throws -> (marker: UInt8, segment: [UInt8])? {
            while true {
                // Skip anything up to the next marker, then any fill bytes.
                while position < data.count && data[position] != 0xFF { position += 1 }
                while position < data.count && data[position] == 0xFF { position += 1 }
                guard position < data.count else { return nil }
                let marker = data[position]
                position += 1

                // Stuffed zero bytes and restart markers left over from scan
                // data, TEM, and a stray start of image: nothing to read.
                if marker == 0x00 || marker == 0x01 || marker == 0xD8 || (0xD0...0xD7).contains(marker) { continue }
                if marker == 0xD9 { return (marker, []) }

                guard position + 2 <= data.count else { throw JPEGDecodingError.truncated }
                let length = Int(data[position]) << 8 | Int(data[position + 1])
                guard length >= 2, position + length <= data.count else { throw JPEGDecodingError.truncated }
                let segment = Array(data[(position + 2)..<(position + length)])
                position += length
                return (marker, segment)
            }
        }
    }

    /// The frame a start-of-frame segment declares, or nil if `marker`
    /// isn't one. Frame types this decoder doesn't handle throw.
    static func readFrame(_ marker: UInt8, _ segment: [UInt8]) throws -> Frame? {
        switch marker {
        case 0xC0, 0xC1:
            return try parseFrame(segment, progressive: false)
        case 0xC2:
            return try parseFrame(segment, progressive: true)
        case 0xC3, 0xCB:
            throw JPEGDecodingError.unsupported("lossless JPEG")
        case 0xC5, 0xC6, 0xC7, 0xCD, 0xCE, 0xCF:
            throw JPEGDecodingError.unsupported("hierarchical JPEG")
        case 0xC9, 0xCA:
            throw JPEGDecodingError.unsupported("arithmetic-coded JPEG")
        default:
            return nil
        }
    }

    /// Records the tables and settings a segment defines; segments that
    /// define none (APPn, COM, ...) are skipped.
    static func readTables(_ marker: UInt8, _ segment: [UInt8], into tables: inout Tables) throws {
        switch marker {
        case 0xDB:
            try parseQuantTables(segment, into: &tables)
        case 0xC4:
            try parseHuffmanTables(segment, into: &tables)
        case 0xDD:
            guard segment.count >= 2 else { throw JPEGDecodingError.corrupt("short restart interval segment") }
            tables.restartInterval = Int(segment[0]) << 8 | Int(segment[1])
        case 0xE0:
            if segment.count >= 5, Array(segment[0..<5]) == Array("JFIF\0".utf8) {
                tables.sawJFIF = true
            }
        case 0xEE:
            if segment.count >= 12, Array(segment[0..<5]) == Array("Adobe".utf8) {
                tables.adobeTransform = Int(segment[11])
            }
        default:
            break
        }
    }

    private static func parseQuantTables(_ segment: [UInt8], into tables: inout Tables) throws {
        var index = 0
        while index < segment.count {
            let precision = Int(segment[index] >> 4)
            let id = Int(segment[index] & 0x0F)
            index += 1
            let size = precision == 0 ? 64 : 128
            guard precision <= 1, index + size <= segment.count else { throw JPEGDecodingError.corrupt("bad quantization table") }
            var table = [Int](repeating: 0, count: 64)
            for k in 0..<64 {
                let value = precision == 0 ? Int(segment[index + k]) : Int(segment[index + 2 * k]) << 8 | Int(segment[index + 2 * k + 1])
                table[zigzag[k]] = value
            }
            tables.quantTables[id] = table
            index += size
        }
    }

    private static func parseHuffmanTables(_ segment: [UInt8], into tables: inout Tables) throws {
        var index = 0
        while index < segment.count {
            guard index + 17 <= segment.count else { throw JPEGDecodingError.corrupt("bad Huffman table") }
            let tableClass = Int(segment[index] >> 4)
            let id = Int(segment[index] & 0x0F)
            let counts = segment[(index + 1)..<(index + 17)].map(Int.init)
            let total = counts.reduce(0, +)
            guard tableClass <= 1, total <= 256, index + 17 + total <= segment.count else { throw JPEGDecodingError.corrupt("bad Huffman table") }
            let symbols = Array(segment[(index + 17)..<(index + 17 + total)])
            let table = try JPEGHuffmanTable(counts: counts, symbols: symbols)
            if tableClass == 0 { tables.dcTables[id] = table } else { tables.acTables[id] = table }
            index += 17 + total
        }
    }

    private static func parseFrame(_ segment: [UInt8], progressive: Bool) throws -> Frame {
        guard segment.count >= 6 else { throw JPEGDecodingError.corrupt("short frame header") }
        guard segment[0] == 8 else { throw JPEGDecodingError.unsupported("\(segment[0])-bit samples") }
        let height = Int(segment[1]) << 8 | Int(segment[2])
        let width = Int(segment[3]) << 8 | Int(segment[4])
        let count = Int(segment[5])
        guard height > 0 else { throw JPEGDecodingError.unsupported("image height defined after the first scan (DNL marker)") }
        guard width > 0 else { throw JPEGDecodingError.corrupt("zero image width") }
        guard width * height <= maximumPixelCount else { throw JPEGDecodingError.unsupported("image larger than \(maximumPixelCount) pixels") }
        guard count != 4 else { throw JPEGDecodingError.unsupported("CMYK or YCCK color (four components)") }
        guard count == 1 || count == 3 else { throw JPEGDecodingError.unsupported("\(count) color components") }
        guard segment.count >= 6 + 3 * count else { throw JPEGDecodingError.corrupt("short frame header") }
        var components: [Component] = []
        for c in 0..<count {
            let base = 6 + 3 * c
            let horizontal = Int(segment[base + 1] >> 4)
            let vertical = Int(segment[base + 1] & 0x0F)
            guard (1...4).contains(horizontal), (1...4).contains(vertical) else { throw JPEGDecodingError.corrupt("bad sampling factors") }
            components.append(Component(id: Int(segment[base]), horizontal: horizontal, vertical: vertical, quantTable: Int(segment[base + 2])))
        }
        let maxHorizontal = components.map(\.horizontal).max() ?? 1
        let maxVertical = components.map(\.vertical).max() ?? 1
        guard components.allSatisfy({ maxHorizontal % $0.horizontal == 0 && maxVertical % $0.vertical == 0 }) else {
            throw JPEGDecodingError.unsupported("chroma subsampled by a fractional ratio")
        }
        return Frame(width: width, height: height, components: components, progressive: progressive)
    }

    static func parseScan(_ segment: [UInt8], frame: Frame) throws -> Scan {
        guard let count = segment.first.map(Int.init), (1...4).contains(count), segment.count >= 1 + 2 * count + 3 else {
            throw JPEGDecodingError.corrupt("short scan header")
        }
        var components: [ScanComponent] = []
        for k in 0..<count {
            let id = Int(segment[1 + 2 * k])
            let tables = segment[2 + 2 * k]
            guard let index = frame.components.firstIndex(where: { $0.id == id }) else { throw JPEGDecodingError.corrupt("scan names an unknown component") }
            guard !components.contains(where: { $0.index == index }) else { throw JPEGDecodingError.corrupt("scan names a component twice") }
            components.append(ScanComponent(index: index, dcTable: Int(tables >> 4), acTable: Int(tables & 0x0F)))
        }
        let approximation = Int(segment[3 + 2 * count])
        return Scan(
            components: components,
            spectralStart: Int(segment[1 + 2 * count]),
            spectralEnd: Int(segment[2 + 2 * count]),
            approximationHigh: approximation >> 4,
            approximationLow: approximation & 0x0F
        )
    }

    /// Zigzag scan position -> natural (row-major) coefficient index.
    static let zigzag: [Int] = [
        0, 1, 8, 16, 9, 2, 3, 10, 17, 24, 32, 25, 18, 11, 4, 5,
        12, 19, 26, 33, 40, 48, 41, 34, 27, 20, 13, 6, 7, 14, 21, 28,
        35, 42, 49, 56, 57, 50, 43, 36, 29, 22, 15, 23, 30, 37, 44, 51,
        58, 59, 52, 45, 38, 31, 39, 46, 53, 60, 61, 54, 47, 55, 62, 63,
    ]
}
