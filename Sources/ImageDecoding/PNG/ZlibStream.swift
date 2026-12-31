/// A zlib stream (RFC 1950): a two-byte header, DEFLATE data, and an
/// Adler-32 of the uncompressed bytes. PNG concatenates its IDAT chunks
/// into exactly one.
enum ZlibStream {
    /// Decompresses `data`, which must inflate to exactly `expectedSize`
    /// bytes, and checks its header and Adler-32.
    static func decompress(_ data: [UInt8], expectedSize: Int) throws -> [UInt8] {
        guard data.count >= 2 else { throw PNGDecodingError.truncated }
        let method = data[0]
        let flags = data[1]
        guard method & 0x0F == 8, method >> 4 <= 7, (Int(method) << 8 | Int(flags)) % 31 == 0 else {
            throw PNGDecodingError.corrupt("bad zlib header")
        }
        guard flags & 0x20 == 0 else { throw PNGDecodingError.corrupt("zlib stream needs a preset dictionary") }

        let result = try Inflater.inflate(data, from: 2, expectedSize: expectedSize)
        guard result.end + 4 <= data.count else { throw PNGDecodingError.truncated }
        let stored = data[result.end..<(result.end + 4)].reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        guard stored == PNGChecksum.adler32(result.output) else {
            throw PNGDecodingError.corrupt("image data checksum (Adler-32) mismatch")
        }
        return result.output
    }
}
