/// The two checksums a PNG file carries: a CRC-32 after every chunk, and an
/// Adler-32 at the end of the zlib stream that holds the image data.
enum PNGChecksum {
    /// The CRC-32 (ISO 3309, polynomial 0xEDB88320) lookup table.
    private static let crcTable: [UInt32] = (0..<256).map { index -> UInt32 in
        var value = UInt32(index)
        for _ in 0..<8 {
            value = value & 1 != 0 ? 0xEDB8_8320 ^ (value >> 1) : value >> 1
        }
        return value
    }

    /// The CRC-32 of `bytes`, as PNG computes it over a chunk's type and data.
    static func crc32<Bytes: Sequence>(_ bytes: Bytes) -> UInt32 where Bytes.Element == UInt8 {
        crcTable.withUnsafeBufferPointer { table in
            var crc: UInt32 = 0xFFFF_FFFF
            for byte in bytes {
                crc = table[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8)
            }
            return ~crc
        }
    }

    /// The Adler-32 of `bytes` (RFC 1950), which zlib appends to the data it
    /// compressed.
    static func adler32(_ bytes: [UInt8]) -> UInt32 {
        // 5552 is the most bytes that can be summed before `b` could
        // overflow 32 bits (zlib's NMAX), so the modulo runs once per run.
        let modulus: UInt32 = 65521
        var a: UInt32 = 1
        var b: UInt32 = 0
        bytes.withUnsafeBufferPointer { buffer in
            var start = 0
            while start < buffer.count {
                let end = min(start + 5552, buffer.count)
                for index in start..<end {
                    a += UInt32(buffer[index])
                    b += a
                }
                a %= modulus
                b %= modulus
                start = end
            }
        }
        return b << 16 | a
    }
}
