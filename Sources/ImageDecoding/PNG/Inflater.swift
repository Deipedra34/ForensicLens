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
            case 1:
                try inflateBlock(&reader, literals: fixedLiterals, distances: fixedDistances, into: output, produced: &produced)
            case 2:
                let (literals, distances) = try readDynamicTables(&reader)
                try inflateBlock(&reader, literals: literals, distances: distances, into: output, produced: &produced)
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

    // MARK: - Huffman blocks

    private static let lengthBases: [Int] = [3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258]
    private static let lengthExtraBits: [Int] = [0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0]
    private static let distanceBases: [Int] = [1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193, 257, 385, 513, 769, 1025, 1537,
                                               2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577]
    private static let distanceExtraBits: [Int] = [0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13]

    /// The fixed codes of block type 1 (RFC 1951 3.2.6). Built from valid
    /// lengths, so they can't fail. The distance code has 32 five-bit codes,
    /// two of them (30 and 31) invalid in a stream, as in zlib.
    private static let fixedLiterals = try! InflateHuffmanTable(lengths: [Int](repeating: 8, count: 144) + [Int](repeating: 9, count: 112)
        + [Int](repeating: 7, count: 24) + [Int](repeating: 8, count: 8))
    private static let fixedDistances = try! InflateHuffmanTable(lengths: [Int](repeating: 5, count: 32))

    private static func inflateBlock(_ reader: inout BitReader, literals: InflateHuffmanTable, distances: InflateHuffmanTable,
                                     into output: UnsafeMutableBufferPointer<UInt8>, produced: inout Int) throws {
        guard let base = output.baseAddress else {
            // Nothing may be written: the only valid content is an
            // immediate end-of-block code.
            guard try reader.decode(literals) == 256 else { throw PNGDecodingError.corrupt(tooMuchData) }
            return
        }
        let capacity = output.count
        while true {
            let symbol = try reader.decode(literals)
            if symbol < 256 {
                guard produced < capacity else { throw PNGDecodingError.corrupt(tooMuchData) }
                base[produced] = UInt8(truncatingIfNeeded: symbol)
                produced += 1
                continue
            }
            if symbol == 256 { return }
            let lengthCode = symbol - 257
            guard lengthCode < 29 else { throw PNGDecodingError.corrupt("invalid length code") }
            let length = try lengthBases[lengthCode] + reader.bits(lengthExtraBits[lengthCode])
            let distanceCode = try reader.decode(distances)
            guard distanceCode < 30 else { throw PNGDecodingError.corrupt("invalid distance code") }
            let distance = try distanceBases[distanceCode] + reader.bits(distanceExtraBits[distanceCode])
            guard distance <= produced else { throw PNGDecodingError.corrupt("a back-reference reaches before the start of the data") }
            guard length <= capacity - produced else { throw PNGDecodingError.corrupt(tooMuchData) }
            // Byte by byte: the source may overlap what's being written.
            var from = produced - distance
            for _ in 0..<length {
                base[produced] = base[from]
                produced += 1
                from += 1
            }
        }
    }

    /// The order code length code lengths are stored in (RFC 1951 3.2.7).
    private static let codeLengthOrder = [16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15]

    /// Reads a dynamic block's header: its literal/length and distance codes,
    /// themselves Huffman-coded with a code length code.
    private static func readDynamicTables(_ reader: inout BitReader) throws -> (InflateHuffmanTable, InflateHuffmanTable) {
        let literalCount = try reader.bits(5) + 257
        let distanceCount = try reader.bits(5) + 1
        let codeLengthCount = try reader.bits(4) + 4
        guard literalCount <= 286, distanceCount <= 30 else { throw PNGDecodingError.corrupt("too many Huffman codes") }

        var codeLengthLengths = [Int](repeating: 0, count: 19)
        for index in 0..<codeLengthCount {
            codeLengthLengths[codeLengthOrder[index]] = try reader.bits(3)
        }
        let codeLengths = try InflateHuffmanTable(lengths: codeLengthLengths, allowIncomplete: false)

        var lengths: [Int] = []
        lengths.reserveCapacity(literalCount + distanceCount)
        while lengths.count < literalCount + distanceCount {
            let symbol = try reader.decode(codeLengths)
            switch symbol {
            case 0..<16:
                lengths.append(symbol)
            case 16:
                guard let previous = lengths.last else { throw PNGDecodingError.corrupt("a repeated code length with nothing before it") }
                let repeats = try 3 + reader.bits(2)
                lengths += [Int](repeating: previous, count: repeats)
            case 17:
                let zeros = try 3 + reader.bits(3)
                lengths += [Int](repeating: 0, count: zeros)
            default:
                let zeros = try 11 + reader.bits(7)
                lengths += [Int](repeating: 0, count: zeros)
            }
        }
        guard lengths.count == literalCount + distanceCount else { throw PNGDecodingError.corrupt("code lengths overrun their count") }
        guard lengths[256] != 0 else { throw PNGDecodingError.corrupt("no end-of-block code") }
        let literals = try InflateHuffmanTable(lengths: Array(lengths[0..<literalCount]))
        let distances = try InflateHuffmanTable(lengths: Array(lengths[literalCount...]))
        return (literals, distances)
    }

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

        /// Decodes one Huffman-coded symbol.
        @inline(__always)
        mutating func decode(_ table: InflateHuffmanTable) throws -> Int {
            if count < InflateHuffmanTable.fastBits { refill() }
            let entry = Int(table.fast[Int(truncatingIfNeeded: buffer) & (InflateHuffmanTable.fastSize - 1)])
            let length = entry & 0x0F
            if entry != 0 && length <= count {
                buffer >>= UInt64(length)
                count -= length
                return entry >> 4
            }
            return try decodeSlowly(table)
        }

        /// Decodes a code bit by bit (longer than the fast table covers, or
        /// near the end of the data), walking the canonical code.
        private mutating func decodeSlowly(_ table: InflateHuffmanTable) throws -> Int {
            var code = 0
            var first = 0
            var index = 0
            for length in 1...15 {
                code |= try bits(1)
                let count = table.counts[length]
                if code - first < count {
                    return table.symbols[index + code - first]
                }
                index += count
                first = (first + count) << 1
                code <<= 1
            }
            throw PNGDecodingError.corrupt("invalid Huffman code")
        }
    }
}

/// A canonical Huffman code for inflating, from its code lengths.
struct InflateHuffmanTable {
    static let fastBits = 9
    static let fastSize = 1 << fastBits

    /// Indexed by the next `fastBits` input bits: `symbol << 4 | length` for
    /// codes up to `fastBits` long, 0 for anything longer.
    let fast: [UInt16]
    /// Codes per length (index 1...15), and the symbols in code order.
    let counts: [Int]
    let symbols: [Int]

    /// Builds the code. An over-subscribed set of lengths is always
    /// corrupt; an incomplete one is accepted only where zlib accepts it,
    /// for a code with a single one-bit symbol (or none), unless
    /// `allowIncomplete` is false.
    init(lengths: [Int], allowIncomplete: Bool = true) throws {
        var counts = [Int](repeating: 0, count: 16)
        for length in lengths {
            guard (0...15).contains(length) else { throw PNGDecodingError.corrupt("bad Huffman code length") }
            counts[length] += 1
        }
        counts[0] = 0
        var left = 1
        for length in 1...15 {
            left = (left << 1) - counts[length]
            guard left >= 0 else { throw PNGDecodingError.corrupt("over-subscribed Huffman code") }
        }
        let longest = (1...15).last { counts[$0] > 0 } ?? 0
        if left > 0 && (!allowIncomplete || longest > 1) {
            throw PNGDecodingError.corrupt("incomplete Huffman code")
        }

        // Symbols sorted by code: by length, then by symbol value.
        var offsets = [Int](repeating: 0, count: 16)
        for length in 1..<15 { offsets[length + 1] = offsets[length] + counts[length] }
        var symbols = [Int](repeating: 0, count: offsets[15] + counts[15])
        var nextCode = [Int](repeating: 0, count: 16)
        var code = 0
        for length in 1...15 {
            code = (code + counts[length - 1]) << 1
            nextCode[length] = code
        }
        var fast = [UInt16](repeating: 0, count: Self.fastSize)
        for (symbol, length) in lengths.enumerated() where length > 0 {
            symbols[offsets[length]] = symbol
            offsets[length] += 1
            let code = nextCode[length]
            nextCode[length] += 1
            guard length <= Self.fastBits else { continue }
            // DEFLATE sends codes most significant bit first, into a stream
            // read least significant bit first: index by the reversed code.
            var reversed = 0
            for bit in 0..<length where code & (1 << bit) != 0 {
                reversed |= 1 << (length - 1 - bit)
            }
            let entry = UInt16(symbol << 4 | length)
            var index = reversed
            while index < Self.fastSize {
                fast[index] = entry
                index += 1 << length
            }
        }
        self.fast = fast
        self.counts = counts
        self.symbols = symbols
    }
}
