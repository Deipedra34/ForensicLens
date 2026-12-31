/// A PNG decoder, in pure Swift. So far it reads and checks a file's
/// chunks: the signature, every chunk's CRC (a bad CRC in a critical chunk
/// is an error; an ancillary chunk with a bad CRC is skipped, as libpng
/// does by default), the IHDR fields, chunk order, and the palette.
public enum PNGDecoder {
    /// The eight bytes every PNG starts with.
    public static let signature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]

    /// What the IHDR chunk declares.
    public struct Header: Equatable, Sendable {
        public let width: Int
        public let height: Int
        public let bitDepth: Int
        /// 0 grayscale, 2 RGB, 3 palette, 4 grayscale + alpha, 6 RGBA.
        public let colorType: Int
        public let interlaced: Bool
    }

    /// Reads and checks the header, without decoding the image.
    public static func header(_ data: [UInt8]) throws -> Header {
        var chunks = try PNGChunkReader(data)
        guard let first = try chunks.next() else { throw PNGDecodingError.truncated }
        guard first.type == PNGChunkReader.IHDR else { throw PNGDecodingError.corrupt("the first chunk isn't IHDR") }
        guard first.crcMatches else { throw PNGDecodingError.corrupt("CRC mismatch in the IHDR chunk") }
        return try parseHeader(first.data)
    }

    // MARK: - Chunks

    /// The chunks that make up the image.
    struct ImageChunks {
        let header: Header
        let palette: [UInt8]?
        /// The IDAT chunks' contents, concatenated: one zlib stream.
        let compressedData: [UInt8]
    }

    static func readChunks(_ data: [UInt8]) throws -> ImageChunks {
        var chunks = try PNGChunkReader(data)
        var header: Header?
        var palette: [UInt8]?
        var compressed: [UInt8] = []
        var sawImageData = false
        var imageDataEnded = false
        var sawEnd = false

        while let chunk = try chunks.next() {
            guard chunk.crcMatches else {
                if chunk.isCritical { throw PNGDecodingError.corrupt("CRC mismatch in the \(chunk.name) chunk") }
                continue
            }
            if header == nil && chunk.type != PNGChunkReader.IHDR { throw PNGDecodingError.corrupt("the first chunk isn't IHDR") }
            if sawImageData && chunk.type != PNGChunkReader.IDAT { imageDataEnded = true }

            switch chunk.type {
            case PNGChunkReader.IHDR:
                guard header == nil else { throw PNGDecodingError.corrupt("more than one IHDR chunk") }
                header = try parseHeader(chunk.data)
            case PNGChunkReader.PLTE:
                guard let header, header.colorType != 0, header.colorType != 4 else {
                    throw PNGDecodingError.corrupt("a PLTE chunk in a grayscale image")
                }
                guard palette == nil, !sawImageData else { throw PNGDecodingError.corrupt("a misplaced PLTE chunk") }
                guard !chunk.data.isEmpty, chunk.data.count % 3 == 0, chunk.data.count <= 3 * 256 else {
                    throw PNGDecodingError.corrupt("a PLTE chunk of \(chunk.data.count) bytes")
                }
                palette = Array(chunk.data)
            case PNGChunkReader.IDAT:
                guard !imageDataEnded else { throw PNGDecodingError.corrupt("IDAT chunks that aren't consecutive") }
                sawImageData = true
                compressed += chunk.data
            case PNGChunkReader.IEND:
                sawEnd = true
            default:
                if chunk.isCritical { throw PNGDecodingError.unsupported("unknown critical chunk \(chunk.name)") }
            }
            if sawEnd { break }
        }

        guard let header else { throw PNGDecodingError.truncated }
        guard sawImageData else { throw sawEnd ? PNGDecodingError.corrupt("no image data") : PNGDecodingError.truncated }
        guard sawEnd else { throw PNGDecodingError.truncated }
        if header.colorType == 3 && palette == nil { throw PNGDecodingError.corrupt("a palette image without a PLTE chunk") }
        return ImageChunks(header: header, palette: palette, compressedData: compressed)
    }

    /// The bit depths each color type allows.
    private static let allowedDepths: [Int: Set<Int>] = [0: [1, 2, 4, 8, 16], 2: [8, 16], 3: [1, 2, 4, 8], 4: [8, 16], 6: [8, 16]]

    static func parseHeader(_ body: ArraySlice<UInt8>) throws -> Header {
        let bytes = Array(body)
        guard bytes.count == 13 else { throw PNGDecodingError.corrupt("an IHDR chunk of \(bytes.count) bytes") }
        func uint32(_ at: Int) -> Int { bytes[at..<(at + 4)].reduce(0) { $0 << 8 | Int($1) } }
        let width = uint32(0)
        let height = uint32(4)
        let bitDepth = Int(bytes[8])
        let colorType = Int(bytes[9])
        guard width > 0, height > 0, width <= Int(Int32.max), height <= Int(Int32.max) else {
            throw PNGDecodingError.corrupt("image size \(width)x\(height)")
        }
        guard let depths = allowedDepths[colorType] else { throw PNGDecodingError.corrupt("color type \(colorType)") }
        guard depths.contains(bitDepth) else { throw PNGDecodingError.corrupt("bit depth \(bitDepth) for color type \(colorType)") }
        guard bytes[10] == 0 else { throw PNGDecodingError.corrupt("compression method \(bytes[10])") }
        guard bytes[11] == 0 else { throw PNGDecodingError.corrupt("filter method \(bytes[11])") }
        guard bytes[12] <= 1 else { throw PNGDecodingError.corrupt("interlace method \(bytes[12])") }
        guard width * height <= DecodingLimits.maximumPixelCount else {
            throw PNGDecodingError.unsupported("more than \(DecodingLimits.maximumPixelCount) pixels")
        }
        return Header(width: width, height: height, bitDepth: bitDepth, colorType: colorType, interlaced: bytes[12] == 1)
    }
}

/// Walks the chunks of a PNG file: length, type, data, CRC.
struct PNGChunkReader {
    static let IHDR: UInt32 = 0x4948_4452
    static let PLTE: UInt32 = 0x504C_5445
    static let IDAT: UInt32 = 0x4944_4154
    static let IEND: UInt32 = 0x4945_4E44
    static let eXIf: UInt32 = 0x6558_4966

    struct Chunk {
        let type: UInt32
        let data: ArraySlice<UInt8>
        let crcMatches: Bool

        /// The four-letter type, for messages.
        var name: String {
            String(decoding: [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: type >> UInt32($0)) }, as: UTF8.self)
        }

        /// Whether a decoder that doesn't know the chunk must give up
        /// (an uppercase first letter).
        var isCritical: Bool { type & 0x2000_0000 == 0 }
    }

    private let data: [UInt8]
    private var position: Int

    /// Checks the signature; throws `.notPNG` if it's missing.
    init(_ data: [UInt8]) throws {
        guard data.count >= 8, Array(data[0..<8]) == PNGDecoder.signature else { throw PNGDecodingError.notPNG }
        self.data = data
        position = 8
    }

    /// The next chunk, or nil at the end of the data.
    mutating func next() throws -> Chunk? {
        guard position < data.count else { return nil }
        guard data.count - position >= 12 else { throw PNGDecodingError.truncated }
        let length = data[position..<(position + 4)].reduce(0) { $0 << 8 | Int($1) }
        let typeBytes = data[(position + 4)..<(position + 8)]
        guard length <= Int(Int32.max) else { throw PNGDecodingError.corrupt("a chunk length of \(length)") }
        guard typeBytes.allSatisfy({ (0x41...0x5A).contains($0) || (0x61...0x7A).contains($0) }) else {
            throw PNGDecodingError.corrupt("a chunk type that isn't four letters")
        }
        guard data.count - position - 12 >= length else { throw PNGDecodingError.truncated }
        let type = typeBytes.reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        let body = data[(position + 8)..<(position + 8 + length)]
        let stored = data[(position + 8 + length)..<(position + 12 + length)].reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        let crc = PNGChecksum.crc32(data[(position + 4)..<(position + 8 + length)])
        position += 12 + length
        return Chunk(type: type, data: body, crcMatches: crc == stored)
    }
}

/// PNG's row filters (filter method 0).
enum PNGFilter {
    /// Reverses the filters of `rows` consecutive rows in place. Each row
    /// is a filter-type byte and `rowBytes` filtered bytes; `bytesPerPixel`
    /// (at least 1) is how far back the "left" byte is.
    static func unfilter(_ data: UnsafeMutablePointer<UInt8>, rows count: Int, rowBytes: Int, bytesPerPixel: Int) throws {
        let stride = rowBytes + 1
        let left = Swift.min(bytesPerPixel, rowBytes)
        for row in 0..<count {
            let line = data + row * stride + 1
            // The first row's "previous row" is all zeros.
            let previous: UnsafeMutablePointer<UInt8>? = row > 0 ? data + (row - 1) * stride + 1 : nil
            switch data[row * stride] {
            case 0:
                break
            case 1: // Sub
                for i in left..<rowBytes { line[i] &+= line[i - bytesPerPixel] }
            case 2: // Up
                guard let previous else { break }
                for i in 0..<rowBytes { line[i] &+= previous[i] }
            case 3: // Average
                if let previous {
                    for i in 0..<left { line[i] &+= previous[i] >> 1 }
                    for i in left..<rowBytes { line[i] &+= UInt8((Int(line[i - bytesPerPixel]) + Int(previous[i])) >> 1) }
                } else {
                    for i in left..<rowBytes { line[i] &+= line[i - bytesPerPixel] >> 1 }
                }
            case 4: // Paeth
                if let previous {
                    for i in 0..<left { line[i] &+= previous[i] }
                    for i in left..<rowBytes {
                        line[i] &+= paeth(Int(line[i - bytesPerPixel]), Int(previous[i]), Int(previous[i - bytesPerPixel]))
                    }
                } else {
                    // With no previous row, Paeth always predicts the left byte.
                    for i in left..<rowBytes { line[i] &+= line[i - bytesPerPixel] }
                }
            case let type:
                throw PNGDecodingError.corrupt("filter type \(type)")
            }
        }
    }

    @inline(__always)
    static func paeth(_ a: Int, _ b: Int, _ c: Int) -> UInt8 {
        let pa = abs(b - c)
        let pb = abs(a - c)
        let pc = abs(a + b - 2 * c)
        if pa <= pb && pa <= pc { return UInt8(truncatingIfNeeded: a) }
        return UInt8(truncatingIfNeeded: pb <= pc ? b : c)
    }
}
