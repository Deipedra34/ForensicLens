/// A DEFLATE (RFC 1951) decompressor, for the zlib streams PNG stores its
/// image data in.
///
/// The caller always knows exactly how many bytes the stream must inflate
/// to (PNG's image size fixes it), so the output is allocated once at that
/// size and anything that would write past it is an error. That is what
/// makes a decompression bomb -- a few kilobytes inflating to gigabytes --
/// fail fast instead of exhausting memory.
struct Inflater {
    /// The result: the inflated bytes, and where the compressed stream
    /// ended in the input (the first byte after its last block).
    struct Result {
        let output: [UInt8]
        let end: Int
    }

    /// Inflates the DEFLATE stream starting at `start` in `input`, which
    /// must produce exactly `expectedSize` bytes.
    static func inflate(_ input: [UInt8], from start: Int, expectedSize: Int) throws -> Result {
        var output = [UInt8](repeating: 0, count: expectedSize)
        var reader = BitReader(input: input, position: start)
        let produced = try output.withUnsafeMutableBufferPointer { buffer in
            try inflateBlocks(&reader, into: buffer)
        }
        guard produced == expectedSize else { throw PNGDecodingError.corrupt("the image data is shorter than the image") }
        return Result(output: output, end: reader.alignedPosition)
    }

    private static func inflateBlocks(_ reader: inout BitReader, into output: UnsafeMutableBufferPointer<UInt8>) throws -> Int {
        var produced = 0
        var isFinal = false
        while !isFinal {
            isFinal = try reader.bits(1) == 1
            switch try reader.bits(2) {
            case 0:
                try copyStoredBlock(&reader, into: output, produced: &produced)
            case 1, 2:
                throw PNGDecodingError.unsupported("deflate blocks with Huffman codes")
            default:
                throw PNGDecodingError.corrupt("invalid deflate block type")
            }
        }
        return produced
    }

    // MARK: - Stored blocks

    private static func copyStoredBlock(_ reader: inout BitReader, into output: UnsafeMutableBufferPointer<UInt8>, produced: inout Int) throws {
        reader.alignToByte()
        let length = try reader.bits(16)
        let complement = try reader.bits(16)
        guard length == ~complement & 0xFFFF else { throw PNGDecodingError.corrupt("bad stored block length") }
        guard produced + length <= output.count else { throw PNGDecodingError.corrupt(tooMuchData) }
        try reader.copyBytes(length, to: output.baseAddress.map { $0 + produced })
        produced += length
    }

    static let tooMuchData = "the image data inflates to more than the image holds"

    // MARK: - Bits

    /// Reads DEFLATE's bit stream: least significant bit first, through a
    /// 64-bit buffer refilled a byte at a time.
    struct BitReader {
        let input: [UInt8]
        private(set) var position: Int
        private var buffer: UInt64 = 0
        private var count = 0

        init(input: [UInt8], position: Int) {
            self.input = input
            self.position = position
        }

        /// The input position after the stream, once its last block is
        /// read: whole bytes read ahead into the buffer are handed back.
        var alignedPosition: Int {
            position - count / 8
        }

        @inline(__always)
        private mutating func refill() {
            while count <= 56 && position < input.count {
                buffer |= UInt64(input[position]) << UInt64(count)
                position += 1
                count += 8
            }
        }

        /// The next `n` bits (at most 32) as a number.
        @inline(__always)
        mutating func bits(_ n: Int) throws -> Int {
            guard n > 0 else { return 0 }
            if count < n {
                refill()
                guard count >= n else { throw PNGDecodingError.truncated }
            }
            let value = Int(truncatingIfNeeded: buffer & ((1 << UInt64(n)) - 1))
            buffer >>= UInt64(n)
            count -= n
            return value
        }

        /// Discards the bits up to the next byte boundary.
        mutating func alignToByte() {
            let extra = count % 8
            buffer >>= UInt64(extra)
            count -= extra
        }

        /// Copies `length` bytes, which must start on a byte boundary,
        /// to `destination`.
        mutating func copyBytes(_ length: Int, to destination: UnsafeMutablePointer<UInt8>?) throws {
            // Hand back whole buffered bytes, then copy straight from the input.
            position -= count / 8
            buffer = 0
            count = 0
            guard length <= input.count - position else { throw PNGDecodingError.truncated }
            guard length > 0, let destination else { return }
            input.withUnsafeBufferPointer { source in
                guard let start = source.baseAddress else { return }
                destination.initialize(from: start + position, count: length)
            }
            position += length
        }
    }
}
