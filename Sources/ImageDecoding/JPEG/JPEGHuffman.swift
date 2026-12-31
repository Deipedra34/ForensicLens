/// A JPEG Huffman table (ITU T.81 Annex C).
///
/// Codes of up to `lookaheadBits` bits, which are nearly all of the codes an
/// image actually uses, are decoded with one table lookup. Longer ones fall
/// back to the canonical decoding procedure of T.81 F.2.2.3.
struct JPEGHuffmanTable {
    static let lookaheadBits = 9

    /// For each `lookaheadBits`-bit prefix: `(code length << 8) | symbol`,
    /// or 0 when no code that short starts with that prefix.
    let fast: [UInt16]
    /// The largest code of each length 1...16 (-1 when there's none), with a
    /// sentinel at index 17.
    let maxCode: [Int]
    /// The index in `symbols` of each length's first code.
    let valuePointer: [Int]
    /// Each length's first code.
    let minCode: [Int]
    let symbols: [UInt8]

    /// - Parameters:
    ///   - counts: The number of codes of each length 1...16.
    ///   - symbols: The symbols, in code order; as many as `counts` adds up to.
    init(counts: [Int], symbols: [UInt8]) throws {
        guard counts.count == 16, counts.reduce(0, +) == symbols.count else {
            throw JPEGDecodingError.corrupt("bad Huffman table")
        }
        var fast = [UInt16](repeating: 0, count: 1 << Self.lookaheadBits)
        var maxCode = [Int](repeating: -1, count: 18)
        var valuePointer = [Int](repeating: 0, count: 17)
        var minCode = [Int](repeating: 0, count: 17)
        var code = 0
        var k = 0
        for length in 1...16 {
            let count = counts[length - 1]
            if count > 0 {
                valuePointer[length] = k
                minCode[length] = code
                for _ in 0..<count {
                    guard code < (1 << length) else { throw JPEGDecodingError.corrupt("over-subscribed Huffman table") }
                    if length <= Self.lookaheadBits {
                        let shift = Self.lookaheadBits - length
                        let first = code << shift
                        let entry = UInt16(length << 8) | UInt16(symbols[k])
                        for index in first..<(first + (1 << shift)) {
                            fast[index] = entry
                        }
                    }
                    code += 1
                    k += 1
                }
                maxCode[length] = code - 1
            }
            code <<= 1
        }
        maxCode[17] = Int.max
        self.fast = fast
        self.maxCode = maxCode
        self.valuePointer = valuePointer
        self.minCode = minCode
        self.symbols = symbols
    }
}

/// Reads the entropy-coded data of a scan bit by bit, removing the zero
/// byte stuffed after each 0xFF and stopping at the next marker.
///
/// Past the end of the data -- at a marker or the end of the file -- it
/// supplies zero bits, because Huffman decoding looks a few bits ahead.
/// Whether any of those were actually consumed is checked separately
/// (`isPastEnd`), so a truncated scan is reported instead of being decoded
/// from made-up bits.
struct JPEGBitReader {
    private let data: [UInt8]
    /// The next byte to read. Once `marker` is set, its 0xFF.
    private(set) var position: Int
    private var buffer: UInt64 = 0
    private var bitCount = 0
    /// How many of the bits supplied so far were zero padding.
    private var paddingBits = 0
    /// The marker that ended the entropy-coded data, once reached.
    private(set) var marker: UInt8?
    private var reachedEndOfFile = false

    init(data: [UInt8], position: Int) {
        self.data = data
        self.position = position
    }

    /// Whether more bits were consumed than the data holds.
    var isPastEnd: Bool {
        paddingBits > bitCount
    }

    /// Bytes of the file not yet read, entropy-coded or not.
    var remainingBytes: Int {
        data.count - position
    }

    private mutating func fill() {
        while bitCount <= 56 {
            var byte: UInt8 = 0
            if marker == nil && !reachedEndOfFile {
                if position >= data.count {
                    reachedEndOfFile = true
                    paddingBits += 8
                } else if data[position] != 0xFF {
                    byte = data[position]
                    position += 1
                } else if position + 1 >= data.count {
                    reachedEndOfFile = true
                    paddingBits += 8
                } else if data[position + 1] == 0x00 {
                    byte = 0xFF
                    position += 2
                } else if data[position + 1] == 0xFF {
                    // A fill byte before a marker.
                    position += 1
                    continue
                } else {
                    marker = data[position + 1]
                    paddingBits += 8
                }
            } else {
                paddingBits += 8
            }
            buffer = (buffer << 8) | UInt64(byte)
            bitCount += 8
        }
    }

    /// The next `count` bits (at most 32), without consuming them.
    @inline(__always)
    mutating func peek(_ count: Int) -> Int {
        if bitCount < count { fill() }
        let mask: UInt64 = (UInt64(1) << UInt64(count)) - 1
        return Int(truncatingIfNeeded: (buffer >> UInt64(bitCount - count)) & mask)
    }

    @inline(__always)
    mutating func skip(_ count: Int) {
        bitCount -= count
    }

    /// The next `count` bits (at most 32) as an unsigned number.
    @inline(__always)
    mutating func bits(_ count: Int) -> Int {
        guard count > 0 else { return 0 }
        let value = peek(count)
        bitCount -= count
        return value
    }

    @inline(__always)
    mutating func bit() -> Int {
        bits(1)
    }

    /// The next `size` bits, sign-extended as a coefficient value of that
    /// magnitude category (T.81 F.2.2.1).
    @inline(__always)
    mutating func receiveExtend(_ size: Int) -> Int {
        guard size > 0 else { return 0 }
        let value = bits(size)
        return value < (1 << (size - 1)) ? value - (1 << size) + 1 : value
    }

    /// Decodes one Huffman-coded symbol.
    mutating func decode(_ table: JPEGHuffmanTable) throws -> Int {
        let entry = table.fast[peek(JPEGHuffmanTable.lookaheadBits)]
        if entry != 0 {
            bitCount -= Int(entry >> 8)
            return Int(entry & 0xFF)
        }
        var code = bits(JPEGHuffmanTable.lookaheadBits)
        var length = JPEGHuffmanTable.lookaheadBits
        while code > table.maxCode[length] {
            code = (code << 1) | bit()
            length += 1
            guard length <= 16 else { throw JPEGDecodingError.corrupt("invalid Huffman code") }
        }
        let index = table.valuePointer[length] + code - table.minCode[length]
        guard index >= 0, index < table.symbols.count else { throw JPEGDecodingError.corrupt("invalid Huffman code") }
        return Int(table.symbols[index])
    }

    /// Discards the bits left before a restart marker, then steps over the
    /// marker, which must be the next one (any stray bytes before it are
    /// skipped, as other decoders do).
    mutating func consumeRestartMarker() throws {
        buffer = 0
        bitCount = 0
        paddingBits = 0
        if marker == nil {
            while position + 1 < data.count, !(data[position] == 0xFF && data[position + 1] != 0x00 && data[position + 1] != 0xFF) {
                position += 1
            }
            guard position + 1 < data.count else { throw JPEGDecodingError.truncated }
            marker = data[position + 1]
        }
        guard let found = marker, (0xD0...0xD7).contains(found) else {
            throw JPEGDecodingError.corrupt("expected a restart marker")
        }
        marker = nil
        reachedEndOfFile = false
        position += 2
    }
}
